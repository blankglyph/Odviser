package engine

import ast "core:odin/ast"
import "core:strings"

// The position of an allocator describes how to bind the call. Whether the
// returned value uses fresh storage is a separate property of its body or API.
Cleanup_Library :: struct {
    position:int, name,default_value:string, owns,fresh,named_allocator,only_observes_alias:bool,
    view,reads_backing:bool, destroy:int, deletes:bool, source:Source_Location,
    opaque_params:map[int]bool,
    guarded:bool, fresh_guard,release_guard:Cleanup_Predicate, variables:map[int]int,
    alias_source,release_source:Source_Location,
    allocation_expr:^ast.Node `memory_cache:"transient"`,
    allocation_text:string, // survives procedure replay without syntax pointers
    alias:int, alias_name:string, // one-based position of a returned argument
}
Cleanup_Library_Origin :: struct {
    kind:enum { Unknown, Argument, View, Fresh },
    position:int, // Argument, or the allocator formal for Fresh (-1 for context)
    temp:bool,
    at:^ast.Node,
}

// Contracts for core operations whose implementations use builders, platform
// helpers, or several procedures to produce the returned storage.
cleanup_library_contract :: proc(name:string) -> (fresh:bool,alias:int) {
    switch name {
    case "core:mem.alloc","core:mem.alloc_bytes","core:mem.alloc_non_zeroed","core:mem.alloc_bytes_non_zeroed",
         "core:strings.to_upper","core:strings.to_lower",
         "core:strings.clone_from_ptr","core:strings.clone_from_cstring","core:strings.clone_from_bytes",
         "core:strings.split","core:strings.split_lines","core:strings.split_n","core:strings.split_lines_n",
         "core:crypto/hash.hash_bytes","core:crypto/hash.hash_string",
         "core:encoding/hex.encode","core:encoding/hex.decode","core:encoding/base64.encode","core:encoding/base64.decode",
         "core:encoding/uuid.to_string_allocated","core:encoding/json.marshal",
         "core:path/filepath.join","core:os.join_path","core:os.get_executable_directory","core:os.get_executable_path",
         "core:os.user_data_dir","core:os.make_directory_temp","core:os.read_all_directory_by_path",
         "core:os.read_entire_file","core:os.read_entire_file_from_path","core:os.read_entire_file_from_file":
        return true,0
    case "core:strings.replace","core:strings.replace_all":
        // An unchanged string is returned to the caller directly.
        return true,1
    }
    return
}

// Prove simple library results from their reaching definition. Field and
// element writes through a pointer leave the identity of that pointer intact.
// Unsupported statements/expressions supply no evidence of fresh storage.
cleanup_library_model :: proc(b:^Cleanup_Builder,entry:int,api:string) -> Cleanup_Library {
    when MEMORY_CHECKPOINT { memory_group_read(b,entry) }
    if model,ok:=b.library_models[entry]; ok { return model }
    // A recursive return needs evidence outside the recursive call.
    b.library_models[entry]={position= -1}
    info:=cleanup_library_result(b,&b.catalog.entries[entry],api)
    for param,i in b.catalog.entries[entry].params {
        if i>=info.position { break }
        if strings.has_prefix(param.type_name,"..") { info.named_allocator=true; break }
    }
    if info.allocation_expr!=nil { info.allocation_text=source_slice(b.catalog.entries[entry].file,info.allocation_expr) }
    b.library_models[entry]=info
    return info
}

// Storage layout follows aliases and distinct wrappers. Only the standard
// strings.Builder declaration provides the builder allocator contract.
cleanup_storage_layout :: proc(b:^Cleanup_Builder,entry:^Catalog_Entry,typ:^ast.Expr) -> (storage,owns:bool) {
    expr,scope:=typ,entry
    distinct_type:=false
    for depth:=0;expr!=nil && depth<=len(b.declarations)+1;depth+=1 {
        #partial switch n in ast.unparen_expr(expr).derived {
        case ^ast.Distinct_Type: distinct_type=true; expr=n.type
        case ^ast.Pointer_Type,^ast.Multi_Pointer_Type: return true,false
        case ^ast.Array_Type: return n.len==nil,false
        case ^ast.Map_Type,^ast.Dynamic_Array_Type: return true,true
        case ^ast.Ident,^ast.Selector_Expr:
            identity:=cleanup_expr_type_identity(b,scope,expr)
            if identity==b.string_builder_key && !distinct_type { return true,true }
            if identity=="string" || identity=="cstring" || identity=="rawptr" { return true,false }
            decl:=b.declarations[identity]
            if decl<=0 { return }
            scope=&b.catalog.entries[decl-1]; expr=scope.value
        case: return
        }
    }
    return
}

cleanup_library_result :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,api:string) -> (info:Cleanup_Library) {
    info.position= -1
    // The trim helpers inspect runes and return a subslice (or an empty
    // string). UTF-8 decoding reads the input and returns two scalars.
    switch api {
    case "core:strings.trim_space","core:strings.trim_left_space","core:strings.trim_right_space",
         "core:strings.trim_prefix","core:strings.trim_suffix":
        if e.body!=nil && len(e.params)>0 {
            info.view=true; info.alias=1; info.alias_name=e.params[0].name; info.only_observes_alias=true
            info.reads_backing=true; info.source=e.source; return
        }
    case "core:unicode/utf8.decode_rune_in_string","core:unicode/utf8.decode_rune_in_bytes":
        if e.body!=nil { info.reads_backing=true; info.source=e.source; return }
    }
    if len(e.results)==0 {
        cleanup_library_body(b,e,api,nil,&info)
        return
    }
    if e.value==nil { return }
    lit,ok:=e.value.derived.(^ast.Proc_Lit)
    if !ok || lit.type.results==nil || len(lit.type.results.list)==0 { return }
    storage,owns:=cleanup_storage_layout(b,e,lit.type.results.list[0].type)
    if !storage { return }
    info.owns=owns
    context.allocator=b.work
    defaults:=cleanup_defaults(e)
    identities:=cleanup_parameter_identities(b,e)
    for p,i in e.params {
        value:=""; if i<len(defaults) { value=defaults[i] }
        if identities[i]==CLEANUP_ALLOCATOR_TYPE {
            info.position=i; info.name=p.name; info.default_value=value; break
        }
    }
    named,temp:=cleanup_named_alloc(api)
    info.fresh,info.alias=cleanup_library_contract(api)
    info.fresh=info.fresh || named
    if info.fresh && info.position<0 { info.default_value="context.temp_allocator" if temp else "context.allocator" }
    if !info.fresh {
        cleanup_library_body(b,e,api,defaults[:],&info)
        return
    }
    if info.alias!=0 { info.alias_name=e.params[info.alias-1].name }
    return
}

cleanup_library_uses :: proc(x:^ast.Expr,bindings:^map[string]Cleanup_Library_Origin,escapes:^map[int]bool,opaque_call:=false) {
    State :: struct { bindings:^map[string]Cleanup_Library_Origin, escapes:^map[int]bool, opaque:bool }
    state:=State{bindings,escapes,opaque_call}
    visitor:=ast.Visitor{data=&state,visit=proc(v:^ast.Visitor,n:^ast.Node)->^ast.Visitor {
        if n==nil { return nil }
        s:=cast(^State)v.data
        #partial switch node in n.derived {
        case ^ast.Ident: if from:=s.bindings^[node.name]; from.kind==.Argument || from.kind==.View { s.escapes^[from.position]=true }
        case ^ast.Deref_Expr:
            // Reading the pointee does not hand the address to the callee.
            if name_of(ast.unparen_expr(node.expr))!="" { return nil }
        case ^ast.Call_Expr:
            if s.opaque {
                for arg in node.args {
                    actual:=ast.unparen_expr(memory_argument(arg))
                    if u,ok:=actual.derived.(^ast.Unary_Expr); ok && u.op.text=="&" { actual=ast.unparen_expr(u.expr) }
                    origin:=s.bindings^[name_of(actual)]
                    if origin.kind==.Fresh {
                        // The callee may release this allocation through any alias.
                        for _,&v in s.bindings^ { if v==origin { v={} } }
                    }
                }
            }
        case ^ast.Unary_Expr:
            if node.op.text=="&" {
                key:=name_of(ast.unparen_expr(node.expr))
                if from:=s.bindings^[key]; from.kind==.Argument || from.kind==.View { s.escapes^[from.position]=true }
                if key in s.bindings^ { s.bindings^[key]={} }
            }
        }
        return v
    }}
    ast.walk(&visitor,x)
}

cleanup_library_origin :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,api:string,x:^ast.Expr,bindings:map[string]Cleanup_Library_Origin) -> Cleanup_Library_Origin {
    origin:=cleanup_library_expression(b,e,api,x,bindings)
    if origin.kind==.Fresh && origin.at==nil { origin.at=x }
    return origin
}

cleanup_library_expression :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,api:string,x:^ast.Expr,bindings:map[string]Cleanup_Library_Origin) -> Cleanup_Library_Origin {
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Ident: return bindings[n.name]
    case ^ast.Or_Return_Expr: return cleanup_library_origin(b,e,api,n.expr,bindings)
    case ^ast.Slice_Expr:
        from:=cleanup_library_origin(b,e,api,n.expr,bindings)
        if from.kind==.Argument || from.kind==.View {
            // A whole slice preserves the original address and size, including
            // the caller's ability to pass it to delete.
            if n.high!=nil || n.low!=nil && source_slice(e.file,n.low)!="0" { from.kind=.View }
            return from
        }
    case ^ast.Call_Expr:
        callee:=cleanup_callee(b,e,n.expr,bindings,api)
        qualified:=callee.api
        // Transitive imports can lack an indexed body. Temp formatting APIs
        // always return storage from the caller's implicit temp allocator.
        if _,temp:=cleanup_named_alloc(qualified); temp { return {.Fresh,-1,true,nil} }
        if target,ok:=cleanup_library_call(b,n,callee); ok {
            called:=cleanup_library_model(b,target,qualified)
            if called.alias>0 {
                arg:=cleanup_argument_index(n.args,called.alias_name,called.alias-1)
                if called.fresh || arg<0 { return {} }
                from:=cleanup_library_origin(b,e,api,memory_argument(n.args[arg]),bindings)
                if called.view && from.kind==.Argument { from.kind=.View }
                return from
            }
            if !called.fresh { return {} }
            if called.position>=0 {
                arg:=cleanup_argument_index(n.args,called.name,-1 if called.named_allocator else called.position)
                if arg>=0 {
                    return cleanup_library_allocator(b,e,memory_argument(n.args[arg]),bindings)
                }
            }
            if called.default_value=="context.allocator" || called.default_value=="context.temp_allocator" {
                return {.Fresh,-1,called.default_value=="context.temp_allocator",nil}
            }
            return {}
        }
        if !cleanup_make_builtin(qualified) {
            if qualified!="new" && qualified!="new_clone" { return {} }
            arg:=cleanup_argument_index(n.args,"allocator",1)
            if arg<0 { return {.Fresh,-1,false,nil} }
            return cleanup_library_allocator(b,e,memory_argument(n.args[arg]),bindings)
        }
        return cleanup_library_make(b,e,n,bindings)
    }
    return {}
}

// A length or capacity supplies the storage. make(map[K]V, allocator)
// only installs the allocator for a future insertion.
cleanup_library_make :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,call:^ast.Call_Expr,bindings:map[string]Cleanup_Library_Origin) -> Cleanup_Library_Origin {
    if len(call.args)<2 { return {} }
    typ:=source_slice(e.file,memory_argument(call.args[0]))
    needs_length:=strings.has_prefix(typ,"[]") || strings.has_prefix(typ,"[^]")
    allocator:=Cleanup_Library_Origin{.Fresh,-1,false,nil}
    sized,has_capacity:=false,false
    for arg,i in call.args[1:] {
        x:=memory_argument(arg)
        if field,named:=arg.derived.(^ast.Field_Value); named {
            switch name_of(field.field) {
            case "allocator": allocator=cleanup_library_allocator(b,e,x,bindings)
            case "len": if !has_capacity { sized=source_slice(e.file,x)!="0" }
            case "cap","capacity": has_capacity=true; sized=source_slice(e.file,x)!="0"
            }
            continue
        }
        if from:=cleanup_library_allocator(b,e,x,bindings); from.kind==.Fresh { allocator=from; continue }
        _,literal:=x.derived.(^ast.Basic_Lit)
        from:=bindings[name_of(x)]
        if !(i==0 && needs_length || literal || from.kind==.Argument && numeric_type(e.params[from.position].type_name)) { return {} }
        sized=source_slice(e.file,x)!="0"
    }
    if sized { return allocator }
    return {}
}

cleanup_library_allocator :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,x:^ast.Expr,bindings:map[string]Cleanup_Library_Origin) -> Cleanup_Library_Origin {
    switch cleanup_implicit_context_field(x) {
    case "allocator": return {.Fresh,-1,false,nil}
    case "temp_allocator": return {.Fresh,-1,true,nil}
    }
    arg:=bindings[name_of(x)]
    if arg.kind==.Argument && cleanup_parameter_identities(b,e)[arg.position]==CLEANUP_ALLOCATOR_TYPE {
        return {.Fresh,arg.position,false,nil}
    }
    return {}
}
