package engine

import ast "core:odin/ast"

Body_Literal_Body :: struct { literal:^ast.Proc_Lit, scope:Id, enclosing_frame:int }
Body_Forward_Read :: struct { read:Id, frame:int, name:string }

body_explicit_proc_type :: proc(expr:^ast.Expr) -> ^ast.Proc_Type {
    if inner:=ast.unparen_expr(expr); inner!=nil {
        if signature,ok:=inner.derived.(^ast.Proc_Type); ok { return signature }
    }
    return nil
}

body_callable_signature :: proc(b:^Body_Projection,expr:^ast.Expr) -> ^ast.Proc_Type {
    inner:=ast.unparen_expr(expr); if inner==nil { return nil }
    #partial switch n in inner.derived {
    case ^ast.Proc_Lit: return n.type
    case ^ast.Ident:
        if binding,ok:=body_binding(b,n.name); ok { return binding.proc_type }
    }
    return nil
}

// Procedure and type constants are visible throughout the block. Collect
// conditional declarations after the constants used to select their arms.
body_predeclare_constants :: proc(b:^Body_Projection,block:^ast.Block_Stmt) {
    whens:[dynamic]^ast.When_Stmt; defer delete(whens)
    for stmt in block.stmts { if n,ok:=stmt.derived.(^ast.When_Stmt); ok { append(&whens,n) } }
    for stmt in block.stmts {
        decl,ok:=stmt.derived.(^ast.Value_Decl)
        if !ok || decl.is_mutable || len(decl.names)!=len(decl.values) { continue }
        for value,i in decl.values {
            inner:=ast.unparen_expr(value); if inner==nil { continue }
            if structure,is_struct:=inner.derived.(^ast.Struct_Type); is_struct {
                append(&b.bindings,Body_Binding{name=name_of(decl.names[i]),type_name="typeid",frame=b.frame,constant=true,struct_type=structure})
                continue
            }
            if literal,is_proc:=inner.derived.(^ast.Proc_Lit); is_proc {
                append(&b.bindings,Body_Binding{name=name_of(decl.names[i]),type_name=source_slice(b.entry.file,literal.type),
                                              frame=b.frame,constant=true,proc_type=literal.type})
            } else if len(whens)>0 {
                append(&b.bindings,Body_Binding{name=name_of(decl.names[i]),type_name=body_known_type(b,inner),frame=b.frame,constant=true,constant_expr=inner})
            }
        }
    }
    for stmt in whens {
        clause:=stmt
        for clause!=nil {
            choice:=body_when_choice(b,clause.cond); if choice==.Unknown { break }
            arm:=clause.body if choice==.Yes else clause.else_stmt; if arm==nil { break }
            if active,ok:=arm.derived.(^ast.Block_Stmt); ok { body_predeclare_constants(b,active); break }
            clause,_=arm.derived.(^ast.When_Stmt)
        }
    }
}

body_procedure_literal :: proc(b:^Body_Projection,l:^Body_Layout,literal:^ast.Proc_Lit) -> Body_Value {
    signature:=source_slice(b.entry.file,literal.type)
    id:=body_node(b,l.scope,.ProcedureLiteral,"Procedure Literal",signature,literal)
    if literal.body!=nil {
        scope:=create_scope(b.project,b.graph,l.scope,id,"Procedure inputs")
        node_by_id(b.graph,id).body_scope=scope
        append(&b.literal_bodies,Body_Literal_Body{literal,scope,b.frame})
    }
    value:=body_output(b,id,"procedure",signature,0)
    body_place(b,l,id,0); return value
}

body_literal_parameters :: proc(b:^Body_Projection,fields:^ast.Field_List) -> [dynamic]Parameter {
    params:=signature_params(b.entry.file,fields)
    if fields!=nil {
        index:=0
        for field in fields.list {
            count:=max(len(field.names),1)
            if field.type==nil && field.default_value!=nil {
                t:=body_known_type(b,field.default_value)
                for &param in params[index:index+count] { param.type_name=t }
            }
            index+=count
        }
    }
    return params
}

body_bind_signature_fields :: proc(b:^Body_Projection,entry:Id,fields:^ast.Field_List,results:bool) {
    if fields==nil { return }
    for field in fields.list {
        t:=source_slice(b.entry.file,field.type)
        if t=="" { t=body_known_type(b,field.default_value) }
        for name in field.names {
            append(&b.bindings,Body_Binding{name=name_of(name),type_name=t,declaration=entry,
                frame=b.frame,addressable=results,proc_type=body_explicit_proc_type(field.type)})
            if results && b.frames[b.frame].procedure_boundary {
                scope:=scope_by_id(b.graph,b.frames[b.frame].scope)
                append(&scope.named_results,Parameter{name=name_of(name),type_name=t})
            }
        }
    }
}

body_finish_procedure_literals :: proc(b:^Body_Projection) {
    // The enclosing graph is complete before entering these bodies. Each gets
    // its own entry, results and execution cursor. Nested literals join the queue.
    for i:=0; i<len(b.literal_bodies); i+=1 {
        job:=b.literal_bodies[i]
        b.frame=job.enclosing_frame
        _=body_child_frame(b,job.scope)
        b.frames[b.frame].procedure_boundary=true
        b.target=nil; b.block=nil; b.last_defer=0
        entry:=scope_by_id(b.graph,job.scope).entry
        node_by_id(b.graph,entry).source=location(job.literal.type)
        signature:=job.literal.type
        params:=body_literal_parameters(b,signature.params)
        for param in params { _=body_output(b,entry,param.name,param.type_name,0) }; delete(params)
        body_bind_signature_fields(b,entry,signature.params,false)
        body_bind_generic_names(b,job.literal)
        body_bind_signature_fields(b,entry,signature.results,true)
        results:=signature_params(b.entry.file,signature.results); b.results=results[:]
        body_statement(b,job.literal.body,job.scope)
        b.results=nil; delete(results)
    }
    for reference in b.forward_reads {
        b.frame=reference.frame
        if binding,ok:=body_binding(b,reference.name); ok { node_by_id(b.graph,reference.read).callee_id=binding.declaration }
    }
}

// Follow only immutable bindings. A mutable procedure variable can be
// reassigned between its initialization and the call.
procedure_call_literal :: proc(g:^Graph,call:^Node) -> ^Node {
    if call==nil || call.kind!=.Call || call.operation!="Procedure value" || len(call.inputs)<2 { return nil }
    source:=incoming(g,call.id,call.inputs[1].id)
    for hop:=0; source!=nil && hop<len(g.nodes); hop+=1 {
        value:=node_by_id(g,source.from_node); if value==nil { return nil }
        if value.kind==.ProcedureLiteral { return value }
        if value.kind!=.Read { return nil }
        store:=node_by_id(g,value.callee_id)
        if store==nil || store.kind!=.Variable || store.operation!="::" || len(store.inputs)<2 { return nil }
        source=incoming(g,store.id,store.inputs[1].id)
    }
    return nil
}
