package engine

import "base:runtime"
import "core:dynlib"
import "core:fmt"
import "core:slice"
import "core:strings"

// All results belong to the caller's arena. They may borrow Odin strings,
// but contain no pointers into Clang or into a mutable Odin syntax tree.
C_Index :: struct {
    navigation:C_Navigation `json:"-"`,
    compiler,resource_dir:string,
    incomplete:bool,
    units:[dynamic]C_Unit,
    functions:[dynamic]C_Function,
    references:[dynamic]C_Reference,
    bindings:[dynamic]C_Binding,
    exports:[dynamic]C_Export,
    calls:[dynamic]C_Call,
    diagnostics:[dynamic]Diagnostic,
}
C_Unit :: struct {
    file,target:string,
    arguments:[]string,
    includes:[dynamic]string,
    pointer_bits:int,
    parsed,matches_target:bool,
}
C_Function :: struct {
    key,symbol,name,signature:string,
    source,identifier:Source_Location,
    unit:int,
    definition,internal,prototype,c_abi,variadic:bool,
    params:[]string,
    result:string,
}
C_Reference :: struct { from_key,symbol,name:string, source:Source_Location }
C_Status :: enum { Unknown, Resolved, Declaration_Only, Ambiguous, Incompatible, Indirect }
C_Target :: struct {
    status:C_Status,
    key,reason:string,
    source:Source_Location,
    candidates:[dynamic]Source_Location,
}
C_Export :: struct {
    key,symbol:string,
    source:Source_Location,
    c_abi,conditional:bool,
}
C_Binding :: struct {
    key,library,symbol:string,
    paths:[]string,
    source:Source_Location,
    declarations:[dynamic]Source_Location,
    target:C_Target,
}
C_Call :: struct {
    from_key,binding_key,symbol,name:string,
    source:Source_Location,
    target:C_Target,
}

C_Scan :: struct {
    ctx:runtime.Context,
    inputs:^C_Inputs,
    api:^Clang_API,
    unit:int,
    tu:rawptr,
    caller:string,
    files:map[rawptr]string,
    sites:map[Source_Location]int,
}

c_local_file :: proc(s:^C_Scan,file:rawptr) -> string {
    if file==nil { return "" }
    if path,ok:=s.files[file]; ok { return path }
    path:=canonical_path(clang_text(s.api,s.api.getFileName(file)))
    if !c_source_allowed(s.inputs,path) { path="" }
    s.files[file]=path
    return path
}

c_location :: proc(s:^C_Scan,pos:CX_Location) -> Source_Location {
    file:rawptr
    line,column,offset:u32
    s.api.getExpansionLocation(pos,&file,&line,&column,&offset)
    return {c_local_file(s,file),int(line),int(column),int(offset),int(offset)}
}

c_span :: proc(s:^C_Scan,cur:CX_Cursor) -> Source_Location {
    extent:=s.api.getCursorExtent(cur)
    loc:=c_location(s,s.api.getRangeStart(extent))
    end:=c_location(s,s.api.getRangeEnd(extent))
    if loc.file==end.file { loc.end_offset=max(loc.offset,end.offset) }
    return loc
}

c_inclusion :: proc "c" (file:rawptr,stack:^CX_Location,depth:u32,data:rawptr) {
    s:=(^C_Scan)(data)
    context=s.ctx
    path:=c_local_file(s,file)
    if path!="" && s.inputs.job!=nil { c_capture_source(s,file,path) }
    if depth==0 { return }
    if path!="" { append(&s.inputs.index.units[s.unit].includes,path) }
}

c_symbol :: proc(s:^C_Scan,cur:CX_Cursor) -> string {
    usr:=clang_text(s.api,s.api.getCursorUSR(cur))
    if usr=="" { return "" }
    // The USR for static functions can include only the basename. Static
    // inline definitions in a shared header are also distinct in each unit.
    if s.api.getCursorLinkage(cur)==2 { return cat("c:local:",s.inputs.index.units[s.unit].file,"::",usr) }
    // Never bridge two different build targets through the same C USR.
    return cat("c:external:",s.inputs.index.units[s.unit].target,"::",usr)
}

// CXTypeKind values from clang-c/Index.h. Use Clang's target widths even
// when scanning a different architecture from the one running the editor.
c_abi_type :: proc(api:^Clang_API,t:CX_Type) -> string {
    canonical:=api.getCanonicalType(t)
    prefix:string
    switch canonical.kind {
    case 2: return "void"
    case 3: return "bool"
    case 4..=12: prefix="u"
    case 13..=20: prefix="i"
    case 21,22: prefix="f"
    case 101: return "ptr"
    case: return "?"
    }
    size:=api.Type_getSizeOf(canonical)
    if size<=0 { return "?" }
    return fmt.aprintf("%s%d",prefix,8*size)
}

c_function :: proc(s:^C_Scan,cur:CX_Cursor) -> string {
    index,api:=s.inputs.index,s.api
    id:=c_location(s,api.getCursorLocation(cur))
    if id.file=="" { return "" }
    linkage:=api.getCursorLinkage(cur)
    if linkage!=2 && linkage!=4 { return "" }
    name:=clang_text(api,api.getCursorSpelling(cur))
    symbol:=c_symbol(s,cur)
    if symbol=="" || name=="" { return "" }
    id.end_offset+=len(name)
    internal:=linkage==2
    typ:=api.getCursorType(cur)
    signature:=clang_text(api,api.getTypeSpelling(typ))
    definition:=api.isCursorDefinition(cur)!=0
    f:=C_Function{unit=s.unit,name=name,signature=signature,symbol=symbol,internal=internal,
        source=c_span(s,cur),identifier=id,definition=definition,prototype=typ.kind==111,
        c_abi=api.getFunctionTypeCallingConv(typ)==1,variadic=api.isFunctionTypeVariadic(typ)!=0,
        result=c_abi_type(api,api.getResultType(typ))}
    f.key=fmt.aprintf("%s@%s:%d",symbol,id.file,id.offset)
    if definition && !internal && id.file!=index.units[s.unit].file {
        f.key=cat(f.key,"::",index.units[s.unit].file)
    }
    count:=api.getNumArgTypes(typ)
    if count>0 {
        f.params=make([]string,count)
        for &param,i in f.params { param=c_abi_type(api,api.getArgType(typ,u32(i))) }
    }
    // A typedef in a shared prototype can have different representations
    // under different defines, even when its displayed spelling is identical.
    if !internal && !definition {
        if prior,ok:=s.sites[id]; ok {
            previous:=&index.functions[prior]
            if previous.signature==signature && previous.symbol==symbol && previous.result==f.result &&
               previous.c_abi==f.c_abi && slice.equal(previous.params,f.params) { return "" }
            f.key=cat(f.key,"::",index.units[s.unit].file)
        }
        s.sites[id]=len(index.functions)
    }
    append(&index.functions,f)
    return f.key if definition else ""
}

c_visit :: proc "c" (cur,parent:CX_Cursor,data:rawptr) -> u32 {
    s:=(^C_Scan)(data)
    context=s.ctx
    api,index:=s.api,s.inputs.index
    CONTINUE :: 1
    RECURSE :: 2
    FUNCTION :: 8
    DECL_REF :: 101
    CALL :: 103
    switch cur.kind {
    case FUNCTION:
        caller:=c_function(s,cur)
        if caller!="" {
            old:=s.caller; s.caller=caller
            api.visitChildren(cur,c_visit,data)
            s.caller=old
        }
        return CONTINUE
    case CALL,DECL_REF:
        target:=api.getCursorReferenced(cur)
        source:=c_span(s,cur)
        if source.file=="" { return CONTINUE }
        if cur.kind==DECL_REF && target.kind!=FUNCTION { return CONTINUE }
        name:=clang_text(api,api.getCursorSpelling(cur))
        symbol:string
        if target.kind==FUNCTION { symbol=c_symbol(s,target) }
        if cur.kind==DECL_REF {
            if symbol!="" { append(&index.references,C_Reference{s.caller,symbol,name,source}) }
        } else if s.caller!="" {
            call:=C_Call{from_key=s.caller,name=name,source=source,symbol=symbol}
            if target.kind!=FUNCTION { call.target={status=.Indirect,reason="No direct function target"} }
            append(&index.calls,call)
        }
    }
    return RECURSE
}

c_parse_unit :: proc(s:^C_Scan,handle:rawptr) {
    // Clang usually stops at the first missing include. Bound the work
    // for chains of dependencies and allow cancellation between attempts.
    MAX_RETRIES :: 8
    for attempt in 0..=MAX_RETRIES {
        if s.inputs.job!=nil && is_stopping(s.inputs.job) { return }
        if !c_parse_attempt(s,handle,attempt<MAX_RETRIES) { return }
    }
}

c_parse_attempt :: proc(s:^C_Scan,handle:rawptr,can_retry:bool) -> (retry:bool) {
    api,index:=s.api,s.inputs.index
    unit:=&index.units[s.unit]
    s.files=nil
    argv:=make([]cstring,len(unit.arguments)+int(index.resource_dir!=""),context.temp_allocator)
    if index.resource_dir!="" {
        argv[len(unit.arguments)]=strings.clone_to_cstring(cat("-resource-dir=",index.resource_dir),context.temp_allocator)
    }
    for arg,i in unit.arguments { argv[i]=strings.clone_to_cstring(arg,context.temp_allocator) }
    tu:=api.parseTranslationUnit(handle,strings.clone_to_cstring(unit.file,context.temp_allocator),raw_data(argv),i32(len(argv)),nil,0,0)
    if tu==nil { c_problem(index,unit.file,"libclang could not parse this translation unit"); return }
    defer api.disposeTranslationUnit(tu)
    first:=len(index.diagnostics)
    failed:=false
    for i in 0..<api.getNumDiagnostics(tu) {
        d:=api.getDiagnostic(tu,i)
        defer api.disposeDiagnostic(d)
        loc:=c_location(s,api.getDiagnosticLocation(d))
        if loc.file=="" { loc={file=unit.file} }
        warning:=api.getDiagnosticSeverity(d)<3
        append(&index.diagnostics,Diagnostic{message=clang_text(api,api.getDiagnosticSpelling(d)),source=loc,warning=warning})
        if !warning { failed=true }
    }
    if failed && can_retry && c_retry_header(s.inputs,unit,index.diagnostics[first:]) {
        resize(&index.diagnostics,first)
        return true
    }
    // Only the final attempt contributes includes, captured source and AST
    // records. Earlier attempts can have different preprocessing results.
    if info:=api.getTranslationUnitTargetInfo(tu); info!=nil {
        unit.target=clang_text(api,api.TargetInfo_getTriple(info))
        unit.pointer_bits=int(api.TargetInfo_getPointerWidth(info))
        api.TargetInfo_dispose(info)
    }
    s.tu=tu
    api.getInclusions(tu,c_inclusion,s)
    // A recovery AST may contain synthesized functions with invented types.
    if failed { index.incomplete=true; return }
    unit.parsed=true
    unit.matches_target=c_matching_target(s.inputs.catalog.build_target,unit.target)
    api.visitChildren(api.getTranslationUnitCursor(tu),c_visit,s)
    return
}

build_c_index :: proc(c:^Catalog,config:=C_Config{},job:^Job=nil) -> (index:C_Index) {
    if c.cancelled || c.syntax_stale || c.unreadable_source!="" {
        c_problem(&index,c.root,"Cannot resolve C calls against an incomplete Odin catalog")
        return
    }
    inputs:=C_Inputs{catalog=c,index=&index,job=job}
    c_collect_inputs(&inputs,config)
    if job!=nil && len(index.units)==0 { return }
    if len(index.units)>0 {
        index_stage(job,.C_Files,len(index.units))
        api:Clang_API
        if !open_clang(&api) {
            c_problem(&index,c.root,"Cannot load libclang. Set ODVISER_LIBCLANG to its absolute path.")
            return
        }
        defer dynlib.unload_library(api.__handle)
        index.compiler=clang_text(&api,api.getClangVersion())
        index.resource_dir=clang_resource_dir(index.compiler)
        handle:=api.createIndex(0,0)
        if handle==nil { c_problem(&index,c.root,"Cannot create Clang index"); return }
        defer api.disposeIndex(handle)
        scan:=C_Scan{ctx=context,inputs=&inputs,api=&api}
        for _,i in index.units {
            if job!=nil && is_stopping(job) { return }
            scan.unit=i; c_parse_unit(&scan,handle)
            index_advance(job)
        }
    }
    resolve_c_calls(c,&index,config)
    return
}
