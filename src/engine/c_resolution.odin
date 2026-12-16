package engine

import "core:fmt"
import "core:slice"
import "core:strings"

C_Lookup :: struct {
    catalog:^Catalog,
    index:^C_Index,
    symbols,externals:map[string][dynamic]int,
    exports:map[string][dynamic]^Catalog_Entry,
    libraries:map[Catalog_Name]^Catalog_Entry,
}

c_matching_target :: proc(target,triple:string) -> bool {
    os,arch:=fmt.tprintf("%v",ODIN_OS),fmt.tprintf("%v",ODIN_ARCH)
    if target!="" {
        system,_,rest:=strings.partition(target,"_")
        os=ascii_target_part(system)
        arch,_,_=strings.partition(rest,"_")
    }
    cpu,_,platform:=strings.partition(triple,"-")
    switch cpu {
    case "x86_64": cpu="amd64"
    case "i486","i586","i686": cpu="i386"
    case "aarch64": cpu="arm64"
    }
    if !strings.equal_fold(arch,cpu) { return false }
    if strings.equal_fold(os,"darwin") { return strings.contains(platform,"darwin") || strings.contains(platform,"macos") }
    if strings.equal_fold(os,"freestanding") { return strings.contains(platform,"none") || platform=="unknown-unknown" }
    return strings.contains(platform,strings.to_lower(os,context.temp_allocator))
}

// Compare only representations we can establish. Aggregate layout, unknown
// types and varargs require more evidence than a matching linker spelling.
c_odin_type :: proc(c:^Catalog,e:^Catalog_Entry,t:string,bits:int,depth:=0) -> string {
    if depth>16 { return "?" }
    name:=strings.trim_space(t)
    if strings.has_prefix(name,"distinct ") { return c_odin_type(c,e,name[len("distinct "):],bits,depth+1) }
    if strings.has_prefix(name,"^") || strings.has_prefix(name,"[^]") || strings.has_prefix(name,"proc ") { return "ptr" }
    switch name {
    case "rawptr","cstring": return "ptr"
    case "byte": return "u8"
    case "rune": return "i32"
    case "int": return fmt.aprintf("i%d",bits)
    case "uint","uintptr": return fmt.aprintf("u%d",bits)
    case "i8","u8","i16","u16","i32","u32","i64","u64","i128","u128","f32","f64","bool": return name
    }
    path:=e.package_path
    if prefix,dot,member:=strings.partition(name,"."); dot!="" {
        path=c.navigation.body_imports[{e.file,prefix}]
        if path=="" { return "?" }
        name=member
    }
    target:=unique_active_catalog_entry(c,cat(path,"::",name))
    if target==nil || target.kind!=.Type || !ensure_entry_syntax(c,target) || target.value==nil { return "?" }
    return c_odin_type(c,target,source_slice(target.file,target.value),bits,depth+1)
}

c_compatible :: proc(l:^C_Lookup,e:^Catalog_Entry,f:^C_Function) -> (C_Status,string) {
    unit:=&l.index.units[f.unit]
    if !unit.matches_target { return .Incompatible,"C and Odin targets differ" }
    if !f.c_abi { return .Incompatible,"C calling conventions differ" }
    if !f.prototype || f.variadic { return .Unknown,"Unsupported C prototype" }
    if len(e.params)!=len(f.params) || len(e.results)>1 { return .Incompatible,"Different parameter or result count" }
    result:="void"
    if len(e.results)>0 { result=c_odin_type(l.catalog,e,e.results[0].type_name,unit.pointer_bits) }
    if result=="?" || f.result=="?" { return .Unknown,"Unknown result representation" }
    if result!=f.result { return .Incompatible,"Different result representations" }
    for param,i in e.params {
        t:=c_odin_type(l.catalog,e,param.type_name,unit.pointer_bits)
        if t=="?" || f.params[i]=="?" { return .Unknown,fmt.aprintf("Unknown representation for parameter %d",i+1) }
        if t!=f.params[i] { return .Incompatible,fmt.aprintf("Different representations for parameter %d",i+1) }
    }
    return .Resolved,""
}

c_find_binding :: proc(l:^C_Lookup,e:^Catalog_Entry,config:C_Config) -> (binding:C_Binding) {
    binding.key=e.key; binding.library=e.foreign_library; binding.source=e.source
    library,exists:=l.libraries[{e.package_path,e.foreign_library}]
    if library!=nil { binding.paths=library.foreign_paths }
    symbol,abi:=foreign_effective_link(l.catalog,e)
    binding.symbol=symbol
    result:=&binding.target
    if e.conditional || unique_active_catalog_entry(l.catalog,e.key)!=e {
        result.reason="Conditional or non-unique Odin binding"; return
    }
    if exists && library==nil { result.reason="Ambiguous foreign library"; return }
    if symbol=="" { result.reason="Unknown link name"; return }
    if !abi { result.status=.Incompatible; result.reason="No known C calling convention"; return }
    root:=config.library_roots[e.foreign_library]
    if root!="" { root=resolve_path(l.catalog.root,root) }
    definition:^C_Function
    status,reason:=C_Status.Resolved,""
    other_target:=false
    for i in l.externals[symbol] {
        f:=&l.index.functions[i]
        if root!="" && !path_is_within(root,f.source.file) { continue }
        if !l.index.units[f.unit].matches_target { other_target=true; continue }
        if f.definition {
            append(&result.candidates,f.source)
            definition=f
        } else { append(&binding.declarations,f.source) }
        if status==.Resolved { status,reason=c_compatible(l,e,f) }
    }
    if len(result.candidates)>1 {
        result.status=.Ambiguous; result.reason="Multiple external C definitions"
    } else if status!=.Resolved {
        result.status=status; result.reason=reason
    } else if definition!=nil {
        result.status=.Resolved; result.source=definition.source; result.key=definition.key
    } else if len(binding.declarations)>0 {
        result.status=.Declaration_Only; result.reason="No indexed definition"
    } else if other_target {
        result.status=.Incompatible; result.reason="C and Odin targets differ"
    } else { result.reason="No matching external C symbol" }
    return
}

// Direct C calls already carry Clang's referenced symbol, including internal
// linkage. Only an external declaration can lead to an exported Odin body.
c_call_target :: proc(l:^C_Lookup,symbol:string) -> (result:C_Target) {
    sites:=l.symbols[symbol]
    if len(sites)==0 { result.reason="No local declaration"; return }
    first:=&l.index.functions[sites[0]]
    definition:^C_Function
    for i in sites {
        f:=&l.index.functions[i]
        if f.definition { append(&result.candidates,f.source); definition=f }
    }
    export_entry:^Catalog_Entry
    if !first.internal {
        for e in l.exports[first.name] {
            append(&result.candidates,e.source)
            export_entry=e
        }
    }
    if len(result.candidates)>1 {
        result.status=.Ambiguous; result.reason="Multiple definitions or exports"
    } else if definition!=nil {
        for i in sites {
            f:=&l.index.functions[i]
            if f.prototype && definition.prototype && (f.c_abi!=definition.c_abi || f.result!=definition.result ||
               f.variadic!=definition.variadic || !slice.equal(f.params,definition.params)) {
                result.status=.Incompatible; result.reason="Conflicting C prototypes"; return
            }
        }
        result.status=.Resolved; result.source=definition.source; result.key=definition.key
    } else if e:=export_entry; e!=nil {
        if e.conditional || unique_active_catalog_entry(l.catalog,e.key)!=e ||
           !ensure_entry_syntax(l.catalog,e) || e.body==nil {
            result.reason="No unique active exported body"; return
        }
        if !e.foreign_c_abi { result.status=.Incompatible; result.reason="Export does not use the C calling convention"; return }
        for i in sites {
            result.status,result.reason=c_compatible(l,e,&l.index.functions[i])
            if result.status!=.Resolved { return }
        }
        result.key=e.key; result.source=e.source
    } else {
        result.status=.Declaration_Only; result.reason="No indexed definition"
        for i in sites { append(&result.candidates,l.index.functions[i].source) }
    }
    return
}

resolve_c_calls :: proc(c:^Catalog,index:^C_Index,config:C_Config) {
    l:=C_Lookup{catalog=c,index=index}
    for &f,i in index.functions {
        sites:=l.symbols[f.symbol]; append(&sites,i); l.symbols[f.symbol]=sites
        if !f.internal {
            by_name:=l.externals[f.name]; append(&by_name,i); l.externals[f.name]=by_name
        }
    }
    for &e in c.entries {
        if !e.active { continue }
        #partial switch e.foreign_role {
        case .Library:
            key:=Catalog_Name{e.package_path,e.name}
            l.libraries[key]=nil if key in l.libraries || e.conditional else &e
        case .Export:
            symbol,abi:=foreign_effective_link(c,&e)
            append(&index.exports,C_Export{e.key,symbol,e.source,abi,e.conditional})
            if symbol=="" { continue }
            group:=l.exports[symbol]; append(&group,&e); l.exports[symbol]=group
        }
    }
    targets:map[string]C_Target
    for &call in index.calls {
        if call.target.status==.Indirect { continue }
        if call.symbol not_in targets { targets[call.symbol]=c_call_target(&l,call.symbol) }
        call.target=targets[call.symbol]
    }
    // Keep each Odin binding available for navigation, but project each
    // invocation once at its real call site, never at the foreign block.
    bindings:map[string]int
    for &e in c.entries {
        if e.foreign_role!=.Binding || !e.active { continue }
        bindings[e.key]=len(index.bindings)
        append(&index.bindings,c_find_binding(&l,&e,config))
    }
    if len(index.navigation.files)>0 { c_prepare_navigation(&l,targets) }
    for &r in c.relations {
        if r.kind!=.Call || r.unresolved || r.conditional || r.nested_procedure { continue }
        i,ok:=bindings[r.to_key]; if !ok { continue }
        caller:=unique_active_catalog_entry(c,r.from_key)
        if caller==nil || caller.source.file!=r.source.file || caller.source.offset>r.source.offset || caller.source.end_offset<r.source.end_offset { continue }
        b:=&index.bindings[i]
        append(&index.calls,C_Call{from_key=r.from_key,binding_key=b.key,symbol=b.symbol,name=r.label,source=r.source,target=b.target})
    }
}
