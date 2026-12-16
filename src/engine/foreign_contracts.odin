package engine

import ast "core:odin/ast"
import "core:strings"

foreign_size_type :: proc(target,identity:string) -> bool {
    if identity=="uintptr" { return true }
    if target=="" {
        if identity=="uint" { return size_of(uint)==size_of(uintptr) }
        return identity==("u64" if size_of(uintptr)==8 else "u32")
    }
    split:=strings.index_byte(target,'_'); if split<0 { return false }
    arch:=target[split+1:]
    if abi:=strings.index_byte(arch,'_'); abi>=0 { arch=arch[:abi] }
    switch arch {
    case "amd64","arm64","riscv64": return identity=="uint" || identity=="u64"
    case "i386","wasm32","arm32": return identity=="uint" || identity=="u32"
    case "wasm64p32": return identity=="u32"
    }
    return false
}

// Re-evaluate constant attributes in their declaring files after catalog
// resolution. An unresolved expression cannot fall back to the Odin name.
foreign_constant_string :: proc(c:^Catalog,b:^Cleanup_Builder,e:^Catalog_Entry,expr:^ast.Expr,budget:^int) -> (string,bool) {
    if expr==nil || budget^<=0 { return "",false }
    budget^-=1
    #partial switch n in ast.unparen_expr(expr).derived {
    case ^ast.Basic_Lit:
        if n.tok.kind==.String { return strconv_unquote(n.tok.text) }
    case ^ast.Ident,^ast.Selector_Expr:
        target:^Catalog_Entry
        if b!=nil {
            key:=cleanup_type_key(b,e,source_slice(e.file,expr))
            if decl:=b.declarations[key]; decl>0 { target=&b.catalog.entries[decl-1] }
        } else {
            path,name:=e.package_path,name_of(expr)
            if sel,ok:=n.(^ast.Selector_Expr); ok {
                path=c.navigation.body_imports[{e.file,name_of(sel.expr)}]
                if path=="" || sel.field==nil { return "",false }
                name=sel.field.name
            }
            target=unique_active_catalog_entry(c,cat(path,"::",name))
            if !ensure_entry_syntax(c,target) { return "",false }
        }
        if target!=nil && target.kind==.Constant { return foreign_constant_string(c,b,target,target.value,budget) }
    case ^ast.Binary_Expr:
        if n.op.text!="+" { return "",false }
        left,ok:=foreign_constant_string(c,b,e,n.left,budget); if !ok { return "",false }
        right,known:=foreign_constant_string(c,b,e,n.right,budget)
        if known { return cat(left,right),true }
    }
    return "",false
}

// Memory has its own scoped name tables. Navigation uses the same evaluator
// without constructing a cleanup index or attaching unrelated Odin bodies.
foreign_effective_link :: proc(c:^Catalog,e:^Catalog_Entry,b:^Cleanup_Builder=nil) -> (symbol:string,c_abi:bool) {
    if b==nil && (e.foreign_link_name=="" || !e.foreign_c_abi) && !ensure_entry_syntax(c,e) { return "",false }
    cc:ast.Proc_Calling_Convention
    if e.value!=nil {
        if lit,ok:=e.value.derived.(^ast.Proc_Lit); ok { cc=lit.type.calling_convention }
    }
    symbol,c_abi=e.foreign_link_name,e.foreign_c_abi
    if e.foreign_pending!=nil {
        inputs:=e.foreign_pending^
        for attr in ([6]^Foreign_Attribute{&inputs.link,&inputs.prefix,&inputs.suffix,&inputs.block.prefix,&inputs.block.suffix,&inputs.block.convention}) {
            if attr.expr==nil { continue }
            budget:=128
            if value,known:=foreign_constant_string(c,b,e,attr.expr,&budget); known { attr.value=value; attr.expr=nil }
        }
        symbol=foreign_symbol(inputs,e.name)
        c_abi=(e.foreign_role!=.Export || cc!=nil) && foreign_c_convention(cc,inputs.block.convention)
    }
    return
}

// Match reference levels and scalar representations, including the signatures
// of callbacks. A distinct type keeps its Odin identity. Its underlying type
// determines the representation that crosses a C boundary.
foreign_abi_type :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,expr:^ast.Expr,want:string,depth:int) -> bool {
    if expr==nil || depth>64 { return false }
    elem:^ast.Expr
    #partial switch n in ast.unparen_expr(expr).derived {
    case ^ast.Ident,^ast.Selector_Expr:
        identity:=cleanup_expr_type_identity(b,scope,expr)
        if decl:=b.declarations[identity]; decl>0 {
            e:=&b.catalog.entries[decl-1]
            return foreign_abi_type(b,e,e.value,want,depth+1)
        }
        switch want {
        case "handle","data": return identity=="rawptr"
        case "text": return identity=="cstring"
        case "byte": return identity=="u8" || identity=="i8"
        case "bool": return identity==CLEANUP_BOOL_TYPE
        case "size": return foreign_size_type(b.catalog.build_target,identity)
        }
        return identity==want
    case ^ast.Distinct_Type: return foreign_abi_type(b,scope,n.type,want,depth+1)
    case ^ast.Helper_Type: return foreign_abi_type(b,scope,n.type,want,depth+1)
    case ^ast.Enum_Type: return foreign_abi_type(b,scope,n.base_type,want,depth+1)
    case ^ast.Struct_Type,^ast.Union_Type: return want=="record"
    case ^ast.Pointer_Type: elem=n.elem
    case ^ast.Multi_Pointer_Type: elem=n.elem
    case ^ast.Proc_Type:
        if n.calling_convention==nil || !foreign_c_convention(n.calling_convention,{}) { return false }
        switch want {
        case "rollback": return foreign_abi_signature(b,scope,n,{"data"},"",depth+1)
        case "commit": return foreign_abi_signature(b,scope,n,{"data"},"i32",depth+1)
        case "update": return foreign_abi_signature(b,scope,n,{"data","i32","text","text","i64"},"",depth+1)
        case "dialog": return foreign_abi_signature(b,scope,n,{"data","^text","i32"},"",depth+1)
        case "filter": return foreign_abi_signature(b,scope,n,{"data","handle"},"bool",depth+1)
        }
    }
    if elem==nil { return false }
    inner:=""
    switch want {
    case "handle": inner="record"
    case "data","text": inner="byte"
    case: if strings.has_prefix(want,"^") { inner=want[1:] }
    }
    return inner!="" && foreign_abi_type(b,scope,elem,inner,depth+1)
}

foreign_abi_signature :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,sig:^ast.Proc_Type,params:[]string,result:string,depth:=0) -> bool {
    if sig.generic || sig.diverging { return false }
    i:=0
    if sig.params!=nil { for field in sig.params.list {
        if .C_Vararg in field.flags { return false }
        for _ in 0..<max(1,len(field.names)) {
            if i>=len(params) || !foreign_abi_type(b,e,field.type,params[i],depth) { return false }
            i+=1
        }
    } }
    if i!=len(params) { return false }
    if sig.results==nil || len(sig.results.list)==0 { return result=="" }
    if result=="" || len(sig.results.list)!=1 { return false }
    field:=sig.results.list[0]
    return len(field.names)<=1 && foreign_abi_type(b,e,field.type,result,depth)
}

// The public API label also selects the reviewed ownership rule and reference
// shown in Memory overview. The Odin package and declaration names are free
// to differ from those labels.
foreign_contract_api :: proc(b:^Cleanup_Builder,e:^Catalog_Entry) -> (api:string) {
    if e==nil || e.kind!=.Foreign || e.body!=nil || e.value==nil { return "" }
    if cached,ok:=b.foreign_apis[e]; ok { return cached }
    defer { b.foreign_apis[e]=api }
    lit,ok:=e.value.derived.(^ast.Proc_Lit); if !ok { return "" }
    params:[]string
    result:=""
    symbol,c_abi:=foreign_effective_link(b.catalog,e,b)
    if !c_abi { return "" }
    switch symbol {
    case "sqlite3_prepare_v2": params={"handle","text","i32","^handle","^text"}; result="i32"
    case "sqlite3_finalize": params={"handle"}; result="i32"
    case "sqlite3_rollback_hook": params={"handle","rollback","data"}; result="data"
    case "sqlite3_update_hook": params={"handle","update","data"}; result="data"
    case "sqlite3_commit_hook": params={"handle","commit","data"}; result="data"
    case "SDL_malloc": params={"size"}; result="data"
    case "SDL_free": params={"data"}
    case "SDL_realloc": params={"data","size"}; result="data"
    case "SDL_CreateSurface": params={"i32","i32","i32"}; result="handle"
    case "SDL_DestroySurface","SDL_DestroyTexture","TTF_CloseFont": params={"handle"}
    case "SDL_CreateTexture": params={"handle","i32","i32","i32","i32"}; result="handle"
    case "SDL_CreateTextureFromSurface": params={"handle","handle"}; result="handle"
    case "SDL_GetDisplays": params={"^i32"}; result="^u32"
    case "SDL_GetClipboardText": result="text"
    case "SDL_IOFromConstMem": params={"data","size"}; result="handle"
    case "SDL_LoadBMP_IO": params={"handle","bool"}; result="handle"
    case "TTF_OpenFontIO": params={"handle","bool","f32"}; result="handle"
    case "SDL_GetWindowSurface": params={"handle"}; result="handle"
    case "SDL_CloseIO": params={"handle"}; result="bool"
    case "SDL_ShowOpenFileDialog": params={"dialog","data","handle","handle","i32","text","bool"}
    case "SDL_ShowSaveFileDialog": params={"dialog","data","handle","handle","i32","text"}
    case "SDL_ShowOpenFolderDialog": params={"dialog","data","handle","text","bool"}
    case "SDL_ShowFileDialogWithProperties": params={"i32","dialog","data","u32"}
    case "SDL_AddEventWatch": params={"filter","data"}; result="bool"
    case "SDL_SetEventFilter","SDL_RemoveEventWatch": params={"filter","data"}
    case: return ""
    }
    if !foreign_abi_signature(b,e,lit.type,params,result) { return "" }
    if strings.has_prefix(symbol,"SDL_") { return cat("vendor:sdl3.",symbol[4:]) }
    if strings.has_prefix(symbol,"TTF_") { return cat("vendor:sdl3/ttf.",symbol[4:]) }
    return symbol
}
