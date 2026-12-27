package engine

import ast "core:odin/ast"

state_scan_entry :: proc(b:^State_Builder,entry:^Catalog_Entry,conditional:bool) {
    r:=State_Reader{b=b,entry=entry,conditional=conditional,first_parameter=len(b.parameters),reason=.Unsupported}
    #partial switch entry.kind {
    case .Type:
        if typ:=state_decl_type(b,entry); typ.record==entry { state_record(b,entry) }
    case .Global:
        token:=b.globals[{entry.file,entry.source.offset,entry.name}]
        if token==nil { state_gap(&r,nil,"Missing global declaration syntax"); return }
        v:=state_global(&r,entry,token)
        state_record_site(&r,v,.Initialize,entry.value)
        state_rhs(&r,entry.value,v)
    case .Procedure:
        // Each body starts with an empty scope. Reuse only the capacity.
        if entry.nested_literal { r.procedures=b.literal_scopes[entry.value] }
        r.locals=b.locals
        defer { clear(&r.locals); b.locals=r.locals }
        if entry.value==nil || entry.body==nil {
            state_gap(&r,entry.value,"Missing procedure body")
            return
        }
        lit,ok:=entry.value.derived.(^ast.Proc_Lit)
        if !ok { state_gap(&r,entry.value,"Missing procedure signature"); return }
        position:=0
        incomplete:^ast.Node
        for list,i in ([2]^ast.Field_List{lit.type.params,lit.type.results}) {
            if list==nil { continue }
            for f in list.list {
                typ:=state_type(b,entry,f.type)
                if i==0 && len(f.names)==0 { position+=1 }
                for name in f.names {
                    v:=state_binding(name,typ,.Parameter if i==0 else .Result)
                    if i==0 { state_parameter_declare(&r,v,position); position+=1 }
                    v.using_fields=.Using in f.flags
                    append(&r.locals,v)
                }
                if .Using in f.flags && typ.record==nil {
                    state_gap(&r,f,"Unknown using parameter type")
                    incomplete=f
                }
            }
        }
        if len(b.parameters)>r.first_parameter {
            for d in b.c.diagnostics {
                if !d.warning && d.source.file==entry.source.file && d.source.offset>=entry.source.offset && d.source.offset<entry.source.end_offset {
                    incomplete=entry.body
                    break
                }
            }
        }
        if incomplete!=nil { state_parameter_incomplete(&r,incomplete) }
        state_walk(&r,entry.body)
        if len(b.parameters)>r.first_parameter { state_alias_solve(&r) }
    }
}

state_walk :: proc(r:^State_Reader,node:^ast.Node) {
    if node==nil || state_stopping(r.b) { return }
    v:=ast.Visitor{visit=state_visit,data=r}
    ast.walk(&v,node)
}

state_scoped :: proc(r:^State_Reader,node:^ast.Node,conditional:=true) {
    mark,old,exited:=len(r.locals),r.conditional,r.flow.exited
    r.conditional=old || conditional
    state_walk(r,node)
    resize(&r.locals,mark)
    r.conditional,r.flow.exited=old,exited
}

state_statements :: proc(r:^State_Reader,statements:[]^ast.Stmt,scoped:=true) {
    // A deferred block runs at the enclosing exit, and a compile-time
    // when arm contributes its statements directly to the enclosing scope.
    new_scope:=scoped && !r.deferred
    saved,outer:=r.flow.deferred,r.flow.outer_deferred
    pending:=r.flow.pending
    if new_scope { r.flow.outer_deferred=saved }
    parent:=r.procedures
    if scoped { state_predeclare(r,statements,parent) }
    defer r.procedures=parent
    for stmt in statements {
        before:=r.returns
        state_walk(r,stmt)
        // A preceding branch can leave this procedure. This flag is only
        // positive evidence of a guard, never a proof of unconditionality.
        if r.returns!=before { r.conditional=true }
    }
    if scoped && pending!=r.flow.pending { state_alias_apply_defers(r,pending) }
    if new_scope { r.flow.deferred,r.flow.outer_deferred=saved,outer }
}

state_when_arm :: proc(r:^State_Reader,stmt:^ast.Node) {
    if stmt==nil { return }
    // Selected when declarations remain visible in the surrounding block.
    if block,ok:=stmt.derived.(^ast.Block_Stmt); ok { state_statements(r,block.stmts,scoped=false) }
    else { state_walk(r,stmt) }
}

state_declare :: proc(r:^State_Reader,n:^ast.Value_Decl) {
    if state_local_procedure(n)!=nil { return } // already bound at block entry
    // Initializers see the previous bindings, even for simultaneous shadows.
    one:[1]State_Value
    bindings:=one[:] if len(n.names)==1 else make([]State_Value,len(n.names))
    for x,i in n.names {
        typ:=state_type(r.b,r.entry,n.type)
        if n.type==nil && i<len(n.values) { typ=state_infer(r,n.values[i]) }
        // The first result was inferred above, including builtins such as
        // make that return an optional allocator error.
        if n.type==nil && len(n.values)==1 && i>0 {
            if call,ok:=ast.unparen_expr(n.values[0]).derived.(^ast.Call_Expr); ok {
                typ=state_result_type(r.b,state_unshadowed(r,call.expr),i)
            }
        }
        bindings[i]=state_binding(x,typ,.Local)
        bindings[i].using_fields=n.is_using
        if n.is_using && typ.record==nil { state_gap(r,n,"Unknown using declaration type") }
    }
    old:=r.reason; r.reason=.Alias; defer r.reason=old
    if outputs,tuple:=state_tuple(r,n.values[:],len(bindings)); tuple {
        for output,i in outputs {
            if bindings[i].path!="_" { bindings[i].alias=output }
        }
        append(&r.locals,..bindings)
        return
    }
    for rhs,i in n.values {
        if i>=len(bindings) { state_walk(r,rhs); continue }
        v:=&bindings[i]
        if r.first_parameter<len(r.b.parameters) && len(n.names)==len(n.values) && v.path!="_" && state_reference(v.typ) {
            v.alias=state_alias_rhs(r,rhs,v^)
        } else { state_rhs(r,rhs,v^) }
    }
    append(&r.locals,..bindings)
}

// Only the final selector is a destination. A failed receiver lookup or a
// read on the same line is project evidence, not another possible store.
state_assignment :: proc(r:^State_Reader,n:^ast.Assign_Stmt) {
    kind:=State_Access_Kind.Write if n.op.text=="=" else State_Access_Kind.Read_Write
    for lhs,i in n.lhs {
        before:=len(r.b.gaps)
        v:=state_value(r,lhs,true)
        if v.target.owner==nil {
            if sel,ok:=ast.unparen_expr(lhs).derived.(^ast.Selector_Expr); ok && sel.field!=nil {
                if len(r.b.gaps)==before || r.b.gaps[len(r.b.gaps)-1].source!=location(sel.field) {
                    state_gap(r,sel.field,"Unresolved assignment destination")
                }
                r.b.gaps[len(r.b.gaps)-1].destination=sel.field.name
            }
        }
        rhs:^ast.Expr
        if len(n.lhs)==len(n.rhs) { rhs=n.rhs[i] }
        state_parameter_use(r,v,kind)
        state_record_site(r,v,kind,rhs,n)
    }
    // Evaluate all right sides against the pre-assignment environment.
    Binding :: struct { slot:int, value:^State_Alias }
    pending:[]Binding
    parallel:=r.first_parameter<len(r.b.parameters) && n.op.text=="=" && len(n.lhs)==len(n.rhs)
    old:=r.reason; defer r.reason=old
    r.reason=.Store
    if outputs,tuple:=state_tuple(r,n.rhs[:],len(n.lhs)); tuple {
        for output,i in outputs {
            if name_of(n.lhs[i])=="_" { continue }
            if slot:=state_alias_slot(r,n.lhs[i]); slot>=0 {
                state_alias_assign(r,slot,output,n)
            } else {
                state_alias_link(r,output,nil,{token=n.rhs[0],reason=.Store,via_alias=true})
            }
        }
        return
    }
    for rhs,i in n.rhs {
        if parallel {
            if slot:=state_alias_slot(r,n.lhs[i]); slot>=0 {
                if pending==nil { pending=make([]Binding,len(n.rhs),r.b.aliases) }
                r.reason=.Store
                pending[i]={slot+1,state_alias_rhs(r,rhs,r.locals[slot])}
                continue
            }
        }
        r.reason=.Store
        if len(n.rhs)==len(n.lhs) && name_of(n.lhs[i])=="_" { r.reason=.None }
        if _,literal:=ast.unparen_expr(rhs).derived.(^ast.Comp_Lit); literal && i<len(n.lhs) {
            destination:=state_value(r,n.lhs[i],false)
            destination.path=source_slice(r.entry.file,n.lhs[i])
            state_rhs(r,rhs,destination)
        } else { state_walk(r,rhs) }
    }
    for binding in pending {
        if binding.slot>0 { state_alias_assign(r,binding.slot-1,binding.value,n) }
    }
}

state_visit :: proc(visitor:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
    if node==nil { return nil }
    r:=(^State_Reader)(visitor.data)
    if state_stopping(r.b) { return nil }
    mark:=len(r.locals)
    #partial switch n in node.derived {
    case ^ast.Branch_Stmt:
        state_alias_branch(r,n,n.tok.text,n.label!=nil)
        return nil
    case ^ast.Comment_Group,^ast.Implicit_Selector_Expr,^ast.Proc_Lit,
         ^ast.Struct_Type,^ast.Proc_Type,^ast.Enum_Type,^ast.Union_Type,^ast.Field:
        // The catalog indexes each nested procedure as its own declaration.
        return nil
    case ^ast.Bad_Expr,^ast.Bad_Stmt:
        state_parameter_incomplete(r,node)
        return visitor
    case ^ast.Selector_Call_Expr:
        state_parameter_walk(r,n.expr,.Call)
        old:=r.selector_call; r.selector_call=n.call
        state_walk(r,n.call)
        r.selector_call=old
    case ^ast.Binary_Expr:
        if n.op.text=="==" || n.op.text=="!=" {
            state_parameter_walk(r,n.left,.None); state_parameter_walk(r,n.right,.None)
        } else { return visitor }
    case ^ast.Ident,^ast.Implicit,^ast.Selector_Expr,^ast.Deref_Expr,^ast.Index_Expr,^ast.Call_Expr,
         ^ast.Comp_Lit,^ast.Unary_Expr,^ast.Type_Cast,^ast.Type_Assertion:
        v:=state_value(r,(^ast.Expr)(node),true)
        state_parameter_use(r,v,.Read)
        state_record_site(r,v,.Read)
    case ^ast.Field_Value:
        // A named call argument is a parameter label, not a lexical read.
        state_walk(r,n.value)
    case ^ast.Value_Decl: state_declare(r,n)
    case ^ast.Assign_Stmt: state_assignment(r,n)
    case ^ast.Block_Stmt:
        state_statements(r,n.stmts)
        resize(&r.locals,mark)
    case ^ast.Defer_Stmt:
        state_alias_defer(r,n.stmt)
    case ^ast.If_Stmt:
        state_walk(r,n.init); state_walk(r,n.cond)
        state_alias_fork(r,n.body,n.else_stmt)
        resize(&r.locals,mark)
    case ^ast.When_Stmt:
        scope:=Body_Projection{catalog=r.b.c,entry=r.entry,frame= -1}
        switch body_when_choice(&scope,n.cond) {
        case .Yes: state_when_arm(r,n.body)
        case .No: state_when_arm(r,n.else_stmt)
        case .Unknown: state_alias_fork(r,n.body,n.else_stmt,when_arms=true)
        }
    case ^ast.For_Stmt:
        state_walk(r,n.init)
        outer:=state_alias_loop_begin(r,n)
        state_walk(r,n.cond)
        state_scoped(r,n.body)
        state_alias_loop_end(r,n,outer,n.post)
        resize(&r.locals,mark)
    case ^ast.Range_Stmt:
        state_walk(r,n.init)
        container:=state_infer(r,n.expr)
        element:=state_range_element(r,n,container)
        outer:=state_alias_loop_begin(r,n)
        for x,i in n.vals {
            name:=x
            ref,by_ref:=x.derived.(^ast.Unary_Expr)
            if by_ref { name=ref.expr }
            typ:State_Type
            if i==0 && container.map_key!=nil { typ=container.map_key^ }
            else if container.element!=nil && i==int(container.map_key!=nil) { typ=container.element^ }
            binding:=state_binding(name,typ,.Local)
            if i==0 { binding.alias=element }
            if by_ref && r.first_parameter<len(r.b.parameters) {
                // &item is an implicit dereference even for an untracked
                // iterable. Assigning an input into a global element, for
                // example, is a store and cannot rebind a local variable.
                binding.steps=make([]State_Parameter_Step,1,r.b.aliases)
                binding.steps[0]={kind=.Dereference,through=true}
            }
            append(&r.locals,binding)
        }
        state_scoped(r,n.body)
        state_alias_loop_end(r,n,outer)
        resize(&r.locals,mark)
    case ^ast.Inline_Range_Stmt:
        state_parameter_walk(r,n.expr,.Range)
        outer:=state_alias_loop_begin(r,n)
        for name in ([2]^ast.Expr{n.val0,n.val1}) {
            if name!=nil { append(&r.locals,state_binding(name,{},.Local)) }
        }
        state_scoped(r,n.body)
        state_alias_loop_end(r,n,outer)
        resize(&r.locals,mark)
    case ^ast.Switch_Stmt:
        state_walk(r,n.init); state_walk(r,n.cond)
        cases:=state_alias_cases(r)
        prior:=r.flow.cases; r.flow.cases=&cases
        state_scoped(r,n.body)
        r.flow.cases=prior
        state_alias_cases_end(r,cases,n)
        resize(&r.locals,mark)
    case ^ast.Type_Switch_Stmt:
        if n.tag==nil || n.body==nil { state_gap(r,n,"Incomplete type switch"); state_parameter_incomplete(r,n); return nil }
        tag,valid:=n.tag.derived.(^ast.Assign_Stmt)
        block,ok:=n.body.derived.(^ast.Block_Stmt)
        if !valid || !ok { state_gap(r,n,"Unresolved type switch"); state_parameter_incomplete(r,n); return nil }
        for rhs in tag.rhs { state_walk(r,rhs) }
        cases:=state_alias_cases(r)
        prior:=r.flow.cases; r.flow.cases=&cases
        for stmt in block.stmts {
            arm,is_case:=stmt.derived.(^ast.Case_Clause)
            if !is_case { continue }
            typ:State_Type
            if len(arm.list)==1 { typ=state_type(r.b,r.entry,arm.list[0]) }
            for name in tag.lhs { append(&r.locals,state_binding(name,typ,.Local)) }
            old:=r.conditional; r.conditional=true
            state_statements(r,arm.body)
            state_alias_case(r,&cases,arm)
            r.conditional=old; resize(&r.locals,mark)
        }
        r.flow.cases=prior
        state_alias_cases_end(r,cases,n)
    case ^ast.Case_Clause:
        for expr in n.list { state_walk(r,expr) }
        state_statements(r,n.body)
        if r.flow.cases!=nil { state_alias_case(r,r.flow.cases,n) }
        resize(&r.locals,mark)
    case ^ast.Return_Stmt:
        r.returns+=1
        old:=r.reason; r.reason=.Return; defer r.reason=old
        if outputs,tuple:=state_tuple(r,n.results[:],len(r.entry.results)); tuple {
            for output,i in outputs {
                t:=state_result_type(r.b,r.entry,i)
                if !r.result_access && (t.pointers>0 || t.is_slice) && i<int(max(u16)) {
                    state_alias_link(r,output,nil,{token=n.results[0],result=u16(i+1),via_alias=true,conditional=r.conditional,deferred=r.deferred})
                } else { state_alias_link(r,output,nil,{token=n.results[0],reason=.Return,via_alias=true}) }
            }
            state_alias_exit(r)
            return nil
        }
        for x,i in n.results {
            t:=state_result_type(r.b,r.entry,i)
            if _,ok:=ast.unparen_expr(x).derived.(^ast.Comp_Lit); ok {
                state_rhs(r,x,{typ=t,root=.Temporary,path="return",offset=x.pos.offset})
            } else if !r.result_access && (t.pointers>0 || t.is_slice) && i<int(max(u16)) && len(n.results)==len(r.entry.results) && r.first_parameter<len(r.b.parameters) {
                state_operand(r,{},x,u16(i+1))
            } else { state_walk(r,x) }
        }
        state_alias_exit(r)
    case ^ast.Or_Branch_Expr:
        state_walk(r,n.expr)
        state_walk(r,n.label)
        state_alias_branch(r,n,n.token.text,n.label!=nil)
    case ^ast.Or_Return_Expr:
        state_walk(r,n.expr)
        r.returns+=1
    case ^ast.Ternary_If_Expr:
        state_walk(r,n.cond); state_scoped(r,n.x); state_scoped(r,n.y)
    case ^ast.Ternary_When_Expr:
        scope:=Body_Projection{catalog=r.b.c,entry=r.entry,frame= -1}
        switch body_when_choice(&scope,n.cond) {
        case .Yes: state_walk(r,n.x)
        case .No: state_walk(r,n.y)
        case .Unknown: state_scoped(r,n.x); state_scoped(r,n.y)
        }
    case ^ast.Using_Stmt:
        for x in n.list {
            v:=state_value(r,x,true)
            if v.typ.record==nil {
                state_gap(r,x,"Unknown using statement type")
                state_parameter_use(r,v,.Read,.Unresolved)
                continue
            }
            v.using_fields=true
            append(&r.locals,v)
        }
    case: return visitor
    }
    return nil
}
