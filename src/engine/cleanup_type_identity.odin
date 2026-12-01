package engine

import ast "core:odin/ast"
import "core:strings"

CLEANUP_ALLOCATOR_TYPE :: "base:runtime::Allocator"
CLEANUP_BOOL_TYPE :: "base:builtin::bool"

cleanup_builtin_identity :: proc(name:string) -> string {
    switch name {
    case "bool": return CLEANUP_BOOL_TYPE
    case "string": return "string"
    case "rawptr": return "rawptr"
    case "cstring": return "cstring"
    case "u8","byte": return "u8"
    case "i8": return "i8"
    case "i32": return "i32"
    case "u32": return "u32"
    case "i64": return "i64"
    case "u64": return "u64"
    case "uint": return "uint"
    case "uintptr": return "uintptr"
    case "f32": return "f32"
    }
    return ""
}

// Resolve in the file that declared each alias. The standard package identities
// are also available when the catalog was built without indexing the Odin SDK.
cleanup_type_identity :: proc(b:^Cleanup_Builder, scope:^Catalog_Entry, typ:string) -> string {
    if scope==nil || typ=="" { return "" }
    name:=strings.trim_space(typ)
    path:=scope.package_path
    standard:=""
    dot:=strings.index_byte(name,'.')
    if dot>=0 {
        qualifier:=strings.trim_space(name[:dot])
        name=strings.trim_space(name[dot+1:])
        imports:=b.imports[scope.file]
        switch imports[qualifier] {
        case "base:runtime","core:mem": if name=="Allocator" { standard=CLEANUP_ALLOCATOR_TYPE }
        case "base:builtin": standard=cleanup_builtin_identity(name)
        case "core:c":
            // A directly indexed library can refer to core:c even when its
            // transitive imports are outside the catalog.
            switch name {
            case "int","int32_t": standard="i32"
            case "uint","uint32_t": standard="u32"
            case "int64_t","longlong": standard="i64"
            case "size_t": standard="uint"
            case "float": standard="f32"
            case "bool": standard=CLEANUP_BOOL_TYPE
            case "uchar","uint8_t": standard="u8"
            }
        }
        packages:=b.packages[scope.file]
        path=packages[qualifier]
        if path=="" { return standard }
    }
    key:=cat(path,"::",name)
    decl:=b.declarations[key]
    if decl<0 { return "" }
    if decl==0 { return cleanup_builtin_identity(name) if dot<0 else standard }
    if identity,ok:=b.type_identities[decl]; ok { return identity }
    e:=&b.catalog.entries[decl-1]
    if e.key==b.runtime_allocator_key { return CLEANUP_ALLOCATOR_TYPE }
    b.type_identities[decl]="" // break cycles, including cycles through another package
    if e.value==nil || e.kind!=.Type && e.kind!=.Constant { return "" }
    identity:=""
    expr:=ast.unparen_expr(e.value)
    #partial switch _ in expr.derived {
    case ^ast.Ident,^ast.Selector_Expr: identity=cleanup_expr_type_identity(b,e,expr)
    case:
        // A distinct declaration introduces a new identity, as does a struct.
        if e.kind==.Type { identity=e.key }
    }
    b.type_identities[decl]=identity
    return identity
}

cleanup_expr_type_identity :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,expr:^ast.Expr,lexical:^Body_Projection=nil,depth:=0) -> string {
    if expr==nil { return "" }
    root,typ:string
    #partial switch n in ast.unparen_expr(expr).derived {
    case ^ast.Ident: root=n.name; typ=root
    case ^ast.Selector_Expr: root=name_of(n.expr); typ=cat(root,".",n.field.name)
    case: return ""
    }
    if lexical!=nil {
        if binding,local:=body_binding(lexical,root); local {
            if root!=typ || binding.constant_expr==nil || depth>=len(lexical.bindings) { return "" }
            home:=lexical^; home.frame=binding.frame
            return cleanup_expr_type_identity(b,scope,binding.constant_expr,&home,depth+1)
        }
    }
    return cleanup_type_identity(b,scope,typ)
}

cleanup_parameter_identities :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry) -> []string {
    if found,ok:=b.parameter_identities[scope]; ok { return found }
    ids:=make([]string,len(scope.params),b.work)
    b.parameter_identities[scope]=ids
    if scope.value==nil { return ids }
    lit,ok:=scope.value.derived.(^ast.Proc_Lit)
    if !ok || lit.type.params==nil { return ids }
    pos:=0
    for field in lit.type.params.list {
        id:=cleanup_expr_type_identity(b,scope,field.type)
        if field.type==nil && field.default_value!=nil {
            switch cleanup_implicit_context_field(field.default_value) {
            case "allocator","temp_allocator": id=CLEANUP_ALLOCATOR_TYPE
            case:
                name:=name_of(ast.unparen_expr(field.default_value))
                if name=="true" || name=="false" { id=CLEANUP_BOOL_TYPE }
            }
        }
        for _ in 0..<max(1,len(field.names)) {
            if pos>=len(ids) { return ids }
            ids[pos]=id; pos+=1
        }
    }
    return ids
}

// An alias of a record uses the original field slots at both ends of a call.
cleanup_record_aliases :: proc(b:^Cleanup_Builder) {
    for &entry,i in b.catalog.entries {
        if !entry.project_source || entry.kind!=.Type || entry.value==nil || b.declarations[entry.key]!=i+1 { continue }
        #partial switch _ in ast.unparen_expr(entry.value).derived {
        case ^ast.Ident,^ast.Selector_Expr:
            identity:=cleanup_type_identity(b,&entry,entry.name)
            target:=b.declarations[identity]
            if target<=0 { continue }
            decl:=&b.catalog.entries[target-1]
            if _,record:=decl.value.derived.(^ast.Struct_Type); record && decl.project_source {
                b.record_aliases[entry.key]=identity
            }
        }
    }
}

// An implicit literal takes its type from the receiving declaration's scope.
cleanup_expected_type :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,typ:string,expr:^ast.Expr=nil,lexical:^Body_Projection=nil) -> string {
    identity:=cleanup_expr_type_identity(b,scope,expr,lexical) if expr!=nil else cleanup_type_identity(b,scope,typ)
    if identity!="" { return identity }
    return cleanup_type_key(b,scope,typ)
}
