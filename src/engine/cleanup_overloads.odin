package engine

import ast "core:odin/ast"
import "core:strings"

Cleanup_Local_Group :: struct { ref:Cleanup_Callee, expr:^ast.Expr, members:[]Cleanup_Callee }

// Project aliases are already indexed. A dependency can also export an alias
// or use one as a group member. Follow it in the file that declared it.
cleanup_overload_alias :: proc(b:^Cleanup_Builder,ref:Cleanup_Callee) -> Cleanup_Callee {
    next:=ref
    no_locals:map[string]int
    seen:map[int]bool
    for {
        index:=b.declarations[next.key]; if index<=0 { break }
        e:=&b.catalog.entries[index-1]
        if e.kind!=.Constant || e.value==nil { return next }
        if index in seen { break }
        if seen==nil { seen=make(map[int]bool,b.scratch) }
        seen[index]=true
        next=cleanup_callee(b,e,e.value,no_locals,next.api)
    }
    return {}
}

cleanup_overload_members :: proc(b:^Cleanup_Builder,decl:^Catalog_Entry,group:^ast.Proc_Group,api:string,r:^Cleanup_Reader=nil) -> []Cleanup_Callee {
    no_locals:map[string]int
    locals:=r.names if r!=nil else no_locals
    members:=make([]Cleanup_Callee,len(group.args),b.scratch)
    for arg,i in group.args {
        if slot:=locals[name_of(ast.unparen_expr(arg))]; slot!=0 {
            value:=r.values[slot].value.id
            if entry,ok:=b.index.proc_objects[value]; ok { members[i].key=b.catalog.entries[entry].key }
            else if entry,ok:=b.external_values[value]; ok { members[i].key=b.catalog.entries[entry].key }
        } else { members[i]=cleanup_overload_alias(b,cleanup_callee(b,decl,arg,locals,api)) }
    }
    return members
}

cleanup_declared_group :: proc(b:^Cleanup_Builder,ref:Cleanup_Callee) -> (decl:^Catalog_Entry,group:^ast.Proc_Group) {
    target:=cleanup_overload_alias(b,ref)
    if index:=b.declarations[target.key]; index>0 {
        e:=&b.catalog.entries[index-1]
        if e.kind==.Overload && e.value!=nil {
            if g,ok:=ast.unparen_expr(e.value).derived.(^ast.Proc_Group); ok { return e,g }
        }
    }
    return
}

// Return a comparable type only when different identities exclude a match.
// Union injection, subtype promotion, polymorphism and contextual literals
// can all accept an argument whose spelling differs from the formal.
cleanup_overload_type :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,typ:string,lexical:^Body_Projection=nil,depth:=0) -> string {
    if typ=="" { return "" }
    if depth>24 { b.index.type_limited=true; return "" }
    context.allocator=b.scratch
    typ:=strings.trim_space(typ)
    if strings.has_prefix(typ,"^") {
        inner:=cleanup_overload_type(b,scope,typ[1:],lexical,depth+1)
        return cat("^",inner) if inner!="" else ""
    }
    if lexical!=nil {
        root:=typ
        if dot:=strings.index_byte(typ,'.'); dot>=0 { root=typ[:dot] }
        if binding,local:=body_binding(lexical,root); local {
            if root!=typ || binding.constant_expr==nil { return "" }
            home:=lexical^; home.frame=binding.frame
            return cleanup_overload_type(b,scope,source_slice(scope.file,binding.constant_expr),&home,depth+1)
        }
    }
    decl:=b.declarations[cleanup_type_key(b,scope,typ)]
    if decl==0 {
        if typ=="byte" { return "u8" }
        if body_scalar_type(typ) && typ!="rawptr" && typ!="any" && typ!="rune" && typ!="typeid" { return typ }
        return ""
    }
    if decl<0 { return "" }
    e:=&b.catalog.entries[decl-1]
    if e.kind!=.Type || e.value==nil { return "" }
    #partial switch n in ast.unparen_expr(e.value).derived {
    case ^ast.Ident,^ast.Selector_Expr,^ast.Pointer_Type:
        return cleanup_overload_type(b,e,source_slice(e.file,e.value),depth=depth+1)
    case ^ast.Struct_Type:
        if n.poly_params!=nil { return "" }
        if n.fields!=nil { for field in n.fields.list { if .Using in field.flags || .Subtype in field.flags { return "" } } }
        return e.key
    }
    return ""
}

cleanup_overload_argument :: proc(r:^Cleanup_Reader,expr:^ast.Expr,default_literal:=false) -> string {
    context.allocator=r.b.scratch
    x:=ast.unparen_expr(memory_argument(expr))
    scope:=&r.b.catalog.entries[r.entry]
    #partial switch n in x.derived {
    case ^ast.Basic_Lit:
        // A variable initialized from a literal acquires its default type.
        // A literal passed directly remains contextual during overload selection.
        if default_literal {
            #partial switch n.tok.kind {
            case .Integer: return "int"
            case .Float: return "f64"
            case .String: return "string"
            }
        }
    case ^ast.Ident,^ast.Selector_Expr:
        if slot:=r.names[name_of(x)]; slot!=0 { return r.b.slot_types[slot] }
        ref:=cleanup_reader_callee(r,x)
        if decl:=r.b.declarations[ref.key]; decl>0 {
            e:=&r.b.catalog.entries[decl-1]
            return cleanup_overload_type(r.b,e,source_slice(e.file,e.declared_type))
        }
    case ^ast.Type_Cast: return cleanup_overload_type(r.b,scope,source_slice(scope.file,n.type),r.when_scope)
    case ^ast.Comp_Lit: return cleanup_overload_type(r.b,scope,source_slice(scope.file,n.type),r.when_scope)
    case ^ast.Unary_Expr:
        if n.op.text=="&" {
            inner:=cleanup_overload_argument(r,n.expr)
            if inner!="" { return cat("^",inner) }
        }
    case ^ast.Deref_Expr:
        inner:=cleanup_overload_argument(r,n.expr)
        if strings.has_prefix(inner,"^") { return inner[1:] }
    case ^ast.Call_Expr:
        ref:=cleanup_reader_callee(r,n.expr)
        if ref.api=="new" && len(n.args)>0 {
            inner:=cleanup_overload_type(r.b,scope,source_slice(scope.file,memory_argument(n.args[0])),r.when_scope)
            if inner!="" { return cat("^",inner) }
        }
        if target,known:=cleanup_project_call(r.b,n,ref); known {
            e:=&r.b.catalog.entries[target]
            if len(e.results)>0 { return cleanup_overload_type(r.b,e,e.results[0].type_name) }
        }
        operand:=ast.unparen_expr(n.expr)
        _,pointer:=operand.derived.(^ast.Pointer_Type)
        if len(n.args)==1 && (ref.key!="" || pointer) {
            return cleanup_overload_type(r.b,scope,source_slice(scope.file,operand),r.when_scope)
        }
    }
    return ""
}

cleanup_overload_fits :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,call:^ast.Call_Expr,types:[]string) -> bool {
    lit,ok:=e.value.derived.(^ast.Proc_Lit)
    if !ok || lit.type==nil { return true }
    given:=make([]bool,len(e.params),b.scratch)
    fields:=make([]^ast.Field,len(e.params),b.scratch)
    at:=0; variadic:=false
    if lit.type.params!=nil { for field in lit.type.params.list {
        if strings.has_prefix(e.params[at].type_name,"..") { variadic=true }
        for _ in 0..<max(1,len(field.names)) { fields[at]=field; at+=1 }
    } }
    if call.ellipsis.text!="" && !variadic { return false }
    for arg,i in call.args {
        name:=""
        if field,named:=arg.derived.(^ast.Field_Value); named { name=name_of(field.field) }
        pos:=cleanup_argument_position(e.params[:],nil,i,name)
        if pos<0 { return false }
        given[pos]=true
        // Check the type against the same formal used for argument flow.
        // A variadic expansion supplies a slice, not one element.
        if types[i]=="" || call.ellipsis.text!="" || .Any_Int in fields[pos].flags { continue }
        expected:=cleanup_overload_type(b,e,strings.trim_prefix(e.params[pos].type_name,".."))
        if expected!="" && types[i]!=expected { return false }
    }
    for field,pos in fields {
        if !given[pos] && field.default_value==nil && !strings.has_prefix(e.params[pos].type_name,"..") { return false }
    }
    return true
}

// A selected member uses the ordinary direct call/return edges. Several
// feasible declarations feed the same may-call analysis as procedure values.
cleanup_overload_call :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,ref:^Cleanup_Callee) -> []string {
    b:=r.b
    local:=r.b.local_groups[r.names[name_of(ast.unparen_expr(n.expr))]]
    members:=local.members
    library_group:=false
    if members==nil {
        decl,group:=cleanup_declared_group(b,ref^); if group==nil { return nil }
        members=cleanup_overload_members(b,decl,group,ref.api)
        library_group=!decl.project_source
    }
    at:=location(n)
    if at in b.selected_groups {
        delete_key(&b.selected_groups,at); delete_key(&b.calls,at); delete_key(&b.library_calls,at)
    }
    types:=make([]string,len(n.args),b.scratch)
    for arg,i in n.args { types[i]=cleanup_overload_argument(r,arg) }
    candidates:=make([dynamic]string,b.scratch)
    selected:Cleanup_Callee
    for candidate in members {
        entry:=b.declarations[candidate.key]
        if entry<=0 || b.targets[candidate.key]<=0 && b.external_procs[candidate.key]<=0 {
            append(&candidates,""); continue
        }
        e:=&b.catalog.entries[entry-1]
        if e.value!=nil && !cleanup_overload_fits(b,e,n,types) { continue }
        append(&candidates,candidate.key); selected=candidate
    }
    if len(candidates)==0 { return nil }
    if len(candidates)>1 || candidates[0]=="" { return candidates[:] }
    b.selected_groups[at]=ref.key
    member:=b.declarations[selected.key]-1
    if b.targets[selected.key]>0 { b.calls[at]=member }
    else if b.catalog.entries[member].kind==.Procedure { b.library_calls[at]=member }
    // Standard-library contracts can describe the entire exported group.
    if library_group { selected.api=ref.api }
    ref^=selected
    return nil
}
