package engine

import "core:strings"
import ast "core:odin/ast"

Body_Switch_Case :: struct { clause:^ast.Case_Clause, id,scope:Id }

body_switch :: proc(b:^Body_Projection,l:^Body_Layout,stmt:^ast.Stmt) {
    previous:=body_child_frame(b,l.scope); defer { b.frame=previous }
    subject,tag,label:^ast.Expr; block:^ast.Stmt; by_reference,partial:bool
    kind:=Node_Kind.Switch; name:="Switch"
    #partial switch n in stmt.derived {
    case ^ast.Switch_Stmt:
        body_statement(b,n.init,l.scope); subject=n.cond; label=n.label; block=n.body; partial=n.partial
    case ^ast.Type_Switch_Stmt:
        kind=.TypeSwitch; name="Type Switch"; label=n.label; block=n.body; partial=n.partial
        if n.tag!=nil { if assignment,ok:=n.tag.derived.(^ast.Assign_Stmt); ok {
            if len(assignment.rhs)>0 { subject=assignment.rhs[0] }
            if len(assignment.lhs)>0 { tag=assignment.lhs[0] }
        } }
        if tag!=nil { if address,ok:=tag.derived.(^ast.Unary_Expr); ok && address.op.text=="&" { tag=address.expr; by_reference=true } }
    }
    l.base_y=b.cursors[l.scope].y; l.max_y=l.base_y
    values:=body_expression(b,l,subject); defer delete(values)
    operand:=Body_Value{type_name="?"}; if len(values)>0 { operand=values[0] }
    id:=body_node(b,l.scope,kind,name,operand.type_name,stmt)
    body_execution_sockets(b,id,true); if subject!=nil { body_input(b,id,"subject",operand.type_name,operand) }
    body_exec(b,l.scope,id); body_place(b,l,id,operand.rank+1)
    dispatch:=create_scope(b.project,b.graph,l.scope,id,"Case selection")
    node:=node_by_id(b.graph,id); node.body_scope=dispatch
    if partial { node.operation="#partial" }
    if block==nil { return }
    list,ok:=block.derived.(^ast.Block_Stmt); if !ok { return }
    tests:=body_layout(b,dispatch); defer delete(tests.rows)
    selected:=Body_Value{}
    if subject!=nil { selected=body_output(b,scope_by_id(b.graph,dispatch).entry,"subject",operand.type_name,0) }
    cases:[dynamic]Body_Switch_Case; defer delete(cases)
    default_case:Id
    for child in list.stmts {
        clause,valid:=child.derived.(^ast.Case_Clause); if !valid { continue }
        title:="Default"
        if len(clause.list)>0 && b.entry.file!=nil {
            src:=b.entry.file.src; start:=clamp(clause.case_pos.offset+len("case"),0,len(src))
            end:=clamp(clause.terminator.pos.offset,start,len(src))
            title=cat("Case ",strings.trim_space(src[start:end]))
        } else if len(clause.list)>0 { title="Case" }
        case_id:=body_node(b,dispatch,.SwitchCase,title,"",clause)
        body_execution_sockets(b,case_id,true); body_place(b,&tests,case_id,1)
        // The case body is an inline arm of the switch. Its card in the
        // separate selection view opens that same body to inspect it in isolation.
        scope:=create_scope(b.project,b.graph,l.scope,id,title)
        node_by_id(b.graph,case_id).body_scope=scope
        selector:=node_by_id(b.graph,id)
        output:=add_socket(b.project,&selector.outputs,title,"",.Execution)
        append(&selector.branch_arms,Branch_Arm{output_socket=output,scope=scope})
        append(&cases,Body_Switch_Case{clause,case_id,scope})
        if len(clause.list)==0 { default_case=case_id }
    }

    // A failed test leads to the next expression, including calls in a
    // comma-separated list. A successful test enters that clause directly.
    for arm in cases { for pattern in arm.clause.list {
        body_case_match(b,&tests,arm.id,pattern,selected,kind==.TypeSwitch)
    } }
    if default_case!=0 { body_exec(b,dispatch,default_case) }
    else {
        selector:=node_by_id(b.graph,id)
        output:=add_socket(b.project,&selector.outputs,"No match","",.Execution)
        append(&selector.branch_arms,Branch_Arm{output_socket=output})
        exit:=body_node(b,dispatch,.Return,"No match","",nil)
        body_execution_sockets(b,exit,true); body_place(b,&tests,exit,1); body_exec(b,dispatch,exit)
    }

    target:=Body_Control_Target{parent=b.target,node=id,label=name_of(label),is_switch=true}
    b.target=&target; defer { b.target=target.parent }
    for arm,i in cases {
        target.next_case=0; if kind==.Switch && i+1<len(cases) { target.next_case=cases[i+1].id }
        frame:=body_child_frame(b,arm.scope)
        if binding:=name_of(tag); binding!="" && binding!="_" {
            typ:=strings.trim_prefix(operand.type_name,"^")
            if len(arm.clause.list)==1 && name_of(arm.clause.list[0])!="nil" { typ=source_slice(b.entry.file,arm.clause.list[0]) }
            entry:=scope_by_id(b.graph,arm.scope).entry
            _=body_output(b,entry,binding,typ,0)
            mode:="Bind " if !by_reference else "Reference "
            node_by_id(b.graph,arm.id).operation=cat(mode,binding," as ",typ)
            append(&b.bindings,Body_Binding{name=binding,type_name=typ,declaration=entry,frame=b.frame,addressable=by_reference})
        }
        outer,last:=b.block,b.last_defer; b.block=arm.clause; b.last_defer=0
        for child in arm.clause.body { body_statement(b,child,arm.scope) }
        b.frame=frame; b.block=outer; b.last_defer=last
    }
}

body_case_match :: proc(b:^Body_Projection,l:^Body_Layout,case_id:Id,pattern:^ast.Expr,subject:Body_Value,type_switch:bool) {
    text:=source_slice(b.entry.file,pattern); wanted:=subject.type_name
    if subject.node==0 { wanted="bool" }
    value:=Body_Value{type_name=wanted}
    if !type_switch {
        items:=body_expression(b,l,pattern,wanted); if len(items)>0 { value=items[0] }; delete(items)
    }
    name:="Match case"; if type_switch { name="Match type" }; if subject.node==0 { name="Test condition" }
    id:=body_node(b,l.scope,.CaseMatch,name,subject.type_name,pattern)
    body_execution_sockets(b,id,true)
    if subject.node!=0 { body_input(b,id,"subject",subject.type_name,subject) }
    if type_switch {
        if text=="nil" { node_by_id(b.graph,id).name="Match nil" }
        else {
            n:=node_by_id(b.graph,id); socket:=add_socket(b.project,&n.inputs,"type","typeid")
            input:=socket_by_id(n,socket,false); input.has_default=true; input.default_value=text
        }
    } else { body_input(b,id,"case",value.type_name,value) }
    n:=node_by_id(b.graph,id)
    // body_exec uses the first execution output to continue testing.
    add_socket(b.project,&n.outputs,"no match","",.Execution)
    matched:=add_socket(b.project,&n.outputs,"match","",.Execution)
    body_exec(b,l.scope,id); body_place(b,l,id,value.rank+1)
    // All labels of a clause converge on one case body. These routes are
    // mutually exclusive by switch semantics, independently of authored If arms.
    append(&b.graph.links,Link{id=new_id(b.project),from_node=id,from_socket=matched,to_node=case_id,to_socket=node_by_id(b.graph,case_id).inputs[0].id})
}
