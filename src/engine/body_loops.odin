package engine

// Source loops reuse the inline layout of branch arms. Authored loops keep
// their structured body and the acyclic links consumed by the generator.
inline_loop :: proc(n:^Node) -> bool {
    return n!=nil && (n.kind==.While || n.kind==.Range) && len(n.branch_arms)>0
}

Body_Loop :: struct {
    node, entry, condition_scope: Id,
    first: Link,
    unconditional: bool,
}

// The normal statement builder joins branch tails while the graph is acyclic.
// Detach the body entry from the first statement, then use it as the temporary
// iteration endpoint. The final pass substitutes the loop's Repeat socket.
body_close_iteration :: proc(b:^Body_Projection,owner,scope,condition:Id,unconditional:bool) {
    entry:=scope_by_id(b.graph,scope).entry
    loop:=Body_Loop{node=owner,entry=entry,condition_scope=condition,unconditional=unconditional}
    entry_node:=node_by_id(b.graph,entry)
    add_socket(b.project,&entry_node.inputs,"Repeat","",.Execution)
    for link,i in b.graph.links {
        if link.from_node==entry && link.from_socket==entry_node.outputs[0].id {
            loop.first=link
            ordered_remove(&b.graph.links,i)
            break
        }
    }
    if tail:=b.cursors[scope].previous; tail!=0 && tail!=entry {
        _=connect_exec(b.project,b.graph,tail,entry)
    }
    append(&b.loops,loop)
}

// A trailing loop can exit implicitly at the end of a procedure, procedure
// literal or a separately entered block. Give that destination a visible card.
body_loop_exits :: proc(b:^Body_Projection) {
    breaks:=make(map[Id]bool); defer delete(breaks)
    for n in b.graph.nodes { if n.kind==.Break { breaks[n.break_target]=true } }
    exits:=make(map[Id]Id); defer delete(exits)
    for loop in b.loops {
        if outgoing_exec(b.graph,loop.node)!=nil || loop.unconditional && !breaks[loop.node] { continue }
        scope:=scope_by_id(b.graph,node_by_id(b.graph,loop.node).scope)
        owner:=node_by_id(b.graph,scope.owner)
        for branch_arm_for_scope(owner,scope.id)>=0 {
            scope=scope_by_id(b.graph,owner.scope)
            owner=node_by_id(b.graph,scope.owner)
        }
        exit:=exits[scope.id]
        if exit==0 {
            name:="Procedure exit" if scope.id==b.graph.root_scope || owner!=nil && owner.kind==.ProcedureLiteral else "End of scope"
            exit=body_node(b,scope.id,.Return,name,"",nil)
            body_execution_sockets(b,exit,true)
            body_exec(b,scope.id,exit)
            exits[scope.id]=exit
        }
        if outgoing_exec(b.graph,loop.node)==nil { _=connect_exec(b.project,b.graph,loop.node,exit) }
    }
}

body_finish_loops :: proc(b:^Body_Projection) {
    if len(b.loops)==0 { return }
    body_loop_exits(b)
    g:=b.graph
    Endpoint :: struct {node,socket:Id}
    repeats:=make(map[Id]Endpoint); defer delete(repeats)
    for loop in b.loops {
        header:=node_by_id(g,loop.node)
        if after:=outgoing_exec(g,header.id); after!=nil { header.join_node=after.to_node }
        repeat_socket:=pop(&node_by_id(g,loop.entry).inputs)
        append(&header.inputs,repeat_socket)
        repeat:=repeat_socket.id
        repeats[loop.entry]={header.id,repeat}
        header.outputs[0].name="Exit"
        header.outputs[0],header.outputs[1]=header.outputs[1],header.outputs[0]
        body:=header.outputs[0].id
        append(&header.branch_arms,Branch_Arm{scope=header.body_scope,condition_scope=loop.condition_scope,output_socket=body})
        first:=loop.first
        if first.id==0 {
            first=Link{id=new_id(b.project),to_node=header.id,to_socket=repeat,loop_back=true}
        }
        first.from_node=header.id; first.from_socket=body; append(&g.links,first)
        if loop.unconditional {
            // A bare for has no condition-false path. Its breaks still need
            // the lexical successor, which is retained in join_node.
            for link,i in g.links { if link.from_node==header.id && link.from_socket==header.outputs[1].id { ordered_remove(&g.links,i); break } }
            ordered_remove(&header.outputs,1)
        }
    }
    for &n in g.nodes {
        if n.kind!=.Break && n.kind!=.Continue { continue }
        target:=node_by_id(g,n.continue_loop if n.kind==.Continue else n.break_target)
        if !inline_loop(target) { continue }
        dest:=target.join_node
        if n.kind==.Continue {
            dest=target.loop_post
            if dest==0 { dest=scope_by_id(g,target.body_scope).entry }
        }
        if dest==0 { continue }
        output:=add_socket(b.project,&n.outputs,"Next" if n.kind==.Continue else "Exit","",.Execution)
        // An enclosing loop entry is resolved below, even for a labeled jump
        // or a break in the final statement of an enclosing iteration.
        jump:=Link{id=new_id(b.project),from_node=n.id,from_socket=output,to_node=dest}
        if repeat,ok:=repeats[dest]; ok { jump.to_socket=repeat.socket }
        else { jump.to_socket=node_by_id(g,dest).inputs[0].id }
        append(&g.links,jump)
    }
    for &link in g.links {
        if dest,ok:=repeats[link.to_node]; ok {
            link.to_node=dest.node; link.to_socket=dest.socket; link.loop_back=true
        }
    }
    for &n in g.nodes {
        if dest,ok:=repeats[n.join_node]; ok { n.join_node=dest.node }
    }
}
