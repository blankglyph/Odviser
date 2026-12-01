package engine

import "core:fmt"
import "core:strings"
import ast "core:odin/ast"

body_asserted_type :: proc(b:^Body_Projection,n:^ast.Type_Assertion,subject,expected:string) -> string {
    text:=source_slice(b.entry.file,n.type)
    if text!="" && text!="?" { return text }
    typ:=strings.trim_prefix(strings.trim_space(subject),"^")
    entry,alias:=body_named_type(b,typ)
    if entry!=nil && entry.value!=nil {
        if u,ok:=entry.value.derived.(^ast.Union_Type); ok && len(u.variants)==1 && u.poly_params==nil {
            raw:=source_slice(entry.file,u.variants[0]); if alias=="" { return raw }
            params:=qualified_parameters(b.catalog,entry,alias,[]Parameter{{type_name=raw}})
            result:=params[0].type_name; delete(params); return result
        }
    }
    if strings.has_prefix(typ,"Maybe(") && strings.has_suffix(typ,")") {
        // A locally defined Maybe takes precedence over the builtin union.
        local,_:=body_named_type(b,"Maybe")
        if _,bound:=body_binding(b,"Maybe"); local==nil && !bound { return strings.trim_space(typ[6:len(typ)-1]) }
    }
    if strings.has_prefix(typ,"union") {
        file,err:=parse_source_file("assertion-type.odin",cat("package assertion_type\nvalue: ",typ,"\n"))
        if err=="" && len(file.decls)==1 {
            decl,ok:=file.decls[0].derived.(^ast.Value_Decl)
            if ok && decl.type!=nil { if u,ok:=decl.type.derived.(^ast.Union_Type); ok && len(u.variants)==1 { return source_slice(file,u.variants[0]) } }
        }
    }
    if expected!="" { return expected }; return "?"
}

body_type_assertion :: proc(b:^Body_Projection,l:^Body_Layout,n:^ast.Type_Assertion,expected:string,depth:int,optional_ok:bool) -> [dynamic]Body_Value {
    operands:=body_expression(b,l,n.expr,"?",depth); defer delete(operands)
    subject:=Body_Value{type_name="?"}; if len(operands)>0 { subject=operands[0] }
    t:=body_asserted_type(b,n,subject.type_name,expected); rank:=subject.rank+1
    id:=body_node(b,l.scope,.TypeAssertion,"Type Assertion",t,n)
    node_by_id(b.graph,id).operation="Checked assertion" if !optional_ok else "Test and return ok"
    body_execution_sockets(b,id); body_input(b,id,"operand",subject.type_name,subject)
    results:[dynamic]Body_Value; append(&results,body_output(b,id,"value",t,rank))
    if optional_ok { append(&results,body_output(b,id,"ok","bool",rank)) }
    body_place(b,l,id,rank); body_exec(b,l.scope,id); return results
}

body_ternary_type :: proc(b:^Body_Projection,n:^ast.Ternary_If_Expr,expected:string,depth:int) -> string {
    if expected!="" && expected!="?" && expected!="any" { return expected }
    if depth>24 { return "?" }
    a:=body_known_type(b,n.x,depth); c:=body_known_type(b,n.y,depth)
    if a==c { return a }
    if body_untyped_numeric(n.x) && body_untyped_numeric(n.y) && (a=="f64" || c=="f64") { return "f64" }
    if body_implicit_selector(n.x) || name_of(n.x)=="nil" || body_untyped_numeric(n.x) { return c }
    if body_implicit_selector(n.y) || name_of(n.y)=="nil" || body_untyped_numeric(n.y) { return a }
    return "?"
}

// Each alternative has its own execution chain. Only the selected scope is
// entered, and its result sockets correspond to the enclosing card's outputs.
body_value_scope :: proc(b:^Body_Projection,scope:Id,expr:^ast.Expr,hint:string,depth:int) -> [dynamic]Body_Value {
    l:=body_layout(b,scope); defer delete(l.rows)
    values:=body_expression(b,&l,expr,hint,depth)
    id:=body_node(b,scope,.Return,"Result",hint,nil); body_execution_sockets(b,id,true)
    rank:=0
    for value,i in values {
        name:="value" if len(values)==1 else fmt.aprintf("result%d",i+1)
        body_input(b,id,name,value.type_name,value); rank=max(rank,value.rank+1)
    }
    body_place(b,&l,id,rank); body_exec(b,scope,id); return values
}

body_ternary :: proc(b:^Body_Projection,l:^Body_Layout,n:^ast.Ternary_If_Expr,expected:string,depth:int) -> [dynamic]Body_Value {
    conditions:=body_expression(b,l,n.cond,"bool",depth); defer delete(conditions)
    cond:=Body_Value{}; if len(conditions)>0 { cond=conditions[0] }
    hint:=body_ternary_type(b,n,expected,depth)
    id:=body_node(b,l.scope,.Ternary,"Ternary If",hint,n)
    body_execution_sockets(b,id); body_input(b,id,"condition","bool",cond); body_exec(b,l.scope,id)
    yes:=create_scope(b.project,b.graph,l.scope,id,"True expression")
    no:=create_scope(b.project,b.graph,l.scope,id,"False expression")
    node:=node_by_id(b.graph,id); node.body_scope=yes; node.else_scope=no
    a:=body_value_scope(b,yes,n.x,hint,depth); defer delete(a)
    c:=body_value_scope(b,no,n.y,hint,depth); defer delete(c)
    rank:=cond.rank+1; results:[dynamic]Body_Value
    count:=len(a) if len(a)==len(c) && len(a)>0 else 1
    for i in 0..<count {
        t:="?"; if i<len(a) && i<len(c) && a[i].type_name==c[i].type_name { t=a[i].type_name }
        if count==1 && hint!="?" { t=hint }
        name:="value" if count==1 else fmt.aprintf("result%d",i+1)
        append(&results,body_output(b,id,name,t,rank))
    }
    node_by_id(b.graph,id).type_name=results[0].type_name
    body_place(b,l,id,rank); return results
}

body_fallback_literal :: proc(expr:^ast.Expr) -> bool {
    value:=ast.unparen_expr(expr); if value==nil { return false }
    #partial switch n in value.derived {
    case ^ast.Basic_Lit,^ast.Implicit_Selector_Expr: return true
    case ^ast.Ident: return n.name=="true" || n.name=="false" || n.name=="nil"
    }
    return false
}

body_fallback_diverges :: proc(b:^Body_Projection,expr:^ast.Expr) -> bool {
    value:=ast.unparen_expr(expr); if value==nil { return false }
    call,ok:=value.derived.(^ast.Call_Expr); if !ok { return false }
    if sig:=body_callable_signature(b,call.expr); sig!=nil { return sig.diverging }
    if target:=body_call_target(b,call); target!=nil && target.value!=nil {
        if lit,found:=target.value.derived.(^ast.Proc_Lit); found { return lit.type.diverging }
    }
    name:=name_of(call.expr); _,local:=body_binding(b,name)
    return name=="panic" && !local && body_symbol(b,call.expr)==nil
}

body_or_else :: proc(b:^Body_Projection,l:^Body_Layout,n:^ast.Or_Else_Expr,expected:string,depth:int) -> [dynamic]Body_Value {
    left:=body_expression(b,l,n.x,expected,depth,true); defer delete(left)
    diverges:=body_fallback_diverges(b,n.y)
    count:=max(0,len(left)-1)
    // An unresolved call can supply an optional value without a known status
    // socket. Keep the operand intact and infer the result from its fallback.
    unsplit:=len(left)==1 && !diverges
    if unsplit { count=1 }
    hint:=expected
    if len(left)>0 && count>0 && left[0].type_name!="?" { hint=left[0].type_name }
    id:=body_node(b,l.scope,.OrElse,"or_else",hint,n)
    body_execution_sockets(b,id)
    rank:=0
    for value,i in left {
        label:="value"
        if i==len(left)-1 && !unsplit { label="status" }
        else if unsplit { label="operand" }
        else if count>1 { label=fmt.aprintf("value%d",i+1) }
        body_input(b,id,label,value.type_name,value); rank=max(rank,value.rank+1)
    }
    body_exec(b,l.scope,id)
    fallback:[dynamic]Body_Value
    if body_fallback_literal(n.y) {
        fallback=body_expression(b,l,n.y,hint,depth)
        if len(fallback)>0 { body_input(b,id,"fallback",fallback[0].type_name,fallback[0]); rank=max(rank,fallback[0].rank+1) }
    } else {
        scope:=create_scope(b.project,b.graph,l.scope,id,"Fallback expression")
        node_by_id(b.graph,id).body_scope=scope
        if diverges {
            inner:=body_layout(b,scope); defer delete(inner.rows)
            discarded:=body_expression(b,&inner,n.y,hint,depth); delete(discarded)
            cursor:=b.cursors[scope]
            if call:=node_by_id(b.graph,cursor.previous); call!=nil && call.kind==.Call {
                clear(&call.outputs); cursor.previous=0; b.cursors[scope]=cursor
            }
        } else { fallback=body_value_scope(b,scope,n.y,hint,depth) }
    }
    defer delete(fallback)
    results:[dynamic]Body_Value
    if unsplit { count=max(count,len(fallback)) }
    for i in 0..<count {
        t:="?"; if i<len(left) { t=left[i].type_name }
        if t=="?" && i<len(fallback) { t=fallback[i].type_name }
        if t=="?" && i==0 && hint!="" { t=hint }
        name:="value" if count==1 else fmt.aprintf("value%d",i+1)
        append(&results,body_output(b,id,name,t,rank))
    }
    node:=node_by_id(b.graph,id); node.type_name=""; if len(results)>0 { node.type_name=results[0].type_name }
    node.operation="Use fallback on failure"
    if len(left)>0 && !unsplit {
        status:=left[len(left)-1].type_name
        if status=="bool" { node.operation="Use fallback on false" }
        if status=="rawptr" || strings.has_prefix(status,"^") { node.operation="Use fallback on non-nil status" }
    }
    body_place(b,l,id,rank); return results
}
