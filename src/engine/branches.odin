package engine

import "core:fmt"
import "core:strings"

is_branch_selector :: proc(n:^Node) -> bool {
    return n!=nil && (n.kind==.Branch || n.kind==.Switch || n.kind==.TypeSwitch)
}

branch_arm_for_scope :: proc(n:^Node,scope:Id) -> int {
    if scope==0 || n==nil { return -1 }
    for arm,index in n.branch_arms { if arm.scope==scope || arm.condition_scope!=0 && arm.condition_scope==scope { return index } }; return -1
}
branch_arm_for_output :: proc(n:^Node,socket:Id) -> int {
    if !is_branch_selector(n) { return -1 }
    for arm,index in n.branch_arms { if arm.output_socket==socket { return index } }; return -1
}
branch_arm_name :: proc(n:^Node,index:int) -> string {
    if n==nil || index<0 || index>=len(n.branch_arms) { return "Branch" }
    if n.branch_arms[index].condition_socket==0 { return n.branch_arms[index].scope==0 ? "False" : "Else" }
    if index==0 { return "If" }; return fmt.aprintf("Else If %d",index)
}
branch_has_else :: proc(n:^Node) -> bool { return n!=nil && n.kind==.Branch && len(n.branch_arms)>0 && n.branch_arms[len(n.branch_arms)-1].condition_socket==0 && n.branch_arms[len(n.branch_arms)-1].scope!=0 }
scope_owned_by_node :: proc(g:^Graph,n:^Node,scope:Id) -> bool {
    if n==nil { return false }
    if branch_arm_for_scope(n,scope)>=0 { return true }
    return n.body_scope!=0 && n.body_scope==scope || n.else_scope!=0 && n.else_scope==scope
}
branch_arm_route :: proc(g:^Graph,n:^Node,output:Id,entry:^Node,input:Id) -> bool {
    index:=branch_arm_for_output(n,output); if index<0 || entry==nil { return false }
    socket:=socket_by_id(entry,input,false); if socket==nil || socket.kind!=.Execution { return false }
    return entry.id==n.join_node || n.branch_arms[index].scope!=0 && entry.scope==n.branch_arms[index].scope && !hidden_scope_entry(g,entry)
}
branch_route :: proc(p:^Project,g:^Graph,id:Id,index:int) {
    // Internal scope entries retain stable identities, but never receive an
    // arm route. Empty arms connect directly to the shared continuation.
    n:=node_by_id(g,id); if n!=nil && n.join_node!=0 { _=branch_set_join(p,g,id,n.join_node) }
}
rename_branch_arms :: proc(g:^Graph,id:Id) {
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch { return }; n.name="If / Else"; n.type_name="bool"; n.body_scope=0; n.else_scope=0
    for arm,index in n.branch_arms {
        name:=branch_arm_name(n,index)
        if index==0 { n.body_scope=arm.scope }
        if arm.condition_socket==0 { n.else_scope=arm.scope }
        if socket:=socket_by_id(n,arm.condition_socket,false); socket!=nil { socket.name= index==0 ? "condition" : fmt.aprintf("condition %d",index+1); socket.type_name="bool" }
        if socket:=socket_by_id(n,arm.output_socket,true); socket!=nil { socket.name= index==0 ? "True" : name }
        if scope:=scope_by_id(g,arm.scope); scope!=nil { scope.name=strings.clone(name); if entry:=node_by_id(g,scope.entry); entry!=nil { entry.name=strings.clone(name) } }
    }
    // Socket rows follow the arm order even when a new arm is inserted before
    // the existing Else. Retain identities so saved links never move targets.
    inputs,outputs: [dynamic]Socket
    for socket in n.inputs { if socket.kind==.Execution { append(&inputs,socket) } }
    for arm in n.branch_arms {
        if socket:=socket_by_id(n,arm.condition_socket,false); socket!=nil { append(&inputs,socket^) }
        if socket:=socket_by_id(n,arm.output_socket,true); socket!=nil { append(&outputs,socket^) }
    }
    delete(n.inputs); delete(n.outputs); n.inputs=inputs; n.outputs=outputs
}
initialize_branch_arms :: proc(p:^Project,g:^Graph,id:Id) {
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch || len(n.branch_arms)>0 { return }
    condition:Id; for socket in n.inputs { if socket.kind==.Value { condition=socket.id; break } }
    if condition==0 { condition=add_socket(p,&n.inputs,"condition","bool") }
    first,last:=n.body_scope,n.else_scope
    if first==0 { first=create_scope(p,g,n.scope,id,"If"); n=node_by_id(g,id) }
    if last==0 { last=create_scope(p,g,n.scope,id,"Else"); n=node_by_id(g,id) }
    output:=add_socket(p,&n.outputs,"True","",.Execution)
    append(&n.branch_arms,Branch_Arm{condition_socket=condition,output_socket=output,scope=first})
    output=add_socket(p,&n.outputs,"Else","",.Execution)
    append(&n.branch_arms,Branch_Arm{output_socket=output,scope=last})
    rename_branch_arms(g,id); branch_route(p,g,id,0); branch_route(p,g,id,1)
}
position_new_branch_arms :: proc(g:^Graph,id:Id) {
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch { return }
    x:=n.position[0]+flow_node_width(g,n)+80
    y:=n.position[1]+flow_layout_reserved_height(n)+72
    for arm in n.branch_arms {
        if !branch_scope_is_empty(g,arm.scope) { _,hi,found:=flow_scope_bounds(g,arm.scope); if found { y=max(y,hi[1]+72) }; continue }
        if scope:=scope_by_id(g,arm.scope); scope!=nil { if entry:=node_by_id(g,scope.entry); entry!=nil {
            // Existing populated arm trees retain their manual positions. A
            // newly inserted empty arm must find a free lane around them.
            width,height:=flow_node_width(g,entry),flow_layout_node_height(entry)
            for _ in 0..<len(n.branch_arms)+1 {
                blocked:=false
                for other in n.branch_arms { if other.scope==arm.scope || branch_scope_is_empty(g,other.scope) { continue }
                    lo,hi,found:=flow_scope_bounds(g,other.scope)
                    if found && x<hi[0]+72 && x+width>lo[0]-72 && y<hi[1]+72 && y+height>lo[1]-72 { y=hi[1]+72; blocked=true }
                }
                if !blocked { break }
            }
            entry.position={x,y}; y+=flow_layout_node_height(entry)+72
        } }
    }
}
add_branch_elif :: proc(p:^Project,g:^Graph,id:Id) -> (scope:Id,err:string) {
    if g==nil { return 0,"Open an authored graph" }; if g.read_only { return 0,"Source graphs are read-only" }
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch { return 0,"Select an If / Else node" }
    parent:=n.scope; scope=create_scope(p,g,parent,id,"Else If"); n=node_by_id(g,id)
    condition:=add_socket(p,&n.inputs,"condition","bool"); input:=socket_by_id(n,condition,false); input.has_default=true; input.default_value="false"
    output:=add_socket(p,&n.outputs,"Else If","",.Execution)
    index:=len(n.branch_arms); if index>0 && n.branch_arms[index-1].condition_socket==0 { index-=1 }
    append(&n.branch_arms,Branch_Arm{}); for i:=len(n.branch_arms)-1; i>index; i-=1 { n.branch_arms[i]=n.branch_arms[i-1] }
    n.branch_arms[index]=Branch_Arm{condition_socket=condition,output_socket=output,scope=scope}
    rename_branch_arms(g,id); branch_route(p,g,id,index); position_new_branch_arms(g,id); return
}
branch_scope_is_empty :: proc(g:^Graph,scope:Id) -> bool {
    if scope==0 { return true }
    for n in g.nodes { if n.kind!=.Entry && within_scope(g,n.scope,scope) { return false } }; return true
}
remove_empty_branch_arm :: proc(g:^Graph,id:Id,index:int) -> string {
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch || index<0 || index>=len(n.branch_arms) { return "Select a branch arm" }
    arm:=n.branch_arms[index]
    if !branch_scope_is_empty(g,arm.scope) || !branch_scope_is_empty(g,arm.condition_scope) { return "Remove the nodes in this branch before removing the branch" }
    entries:[dynamic]Id; defer delete(entries)
    for scope in ([2]Id{arm.scope,arm.condition_scope}) { if scope==0 { continue }; if s:=scope_by_id(g,scope); s!=nil { append(&entries,s.entry) } }
    for i:=len(g.links)-1; i>=0; i-=1 { link:=g.links[i]; remove:=link.from_node==id && link.from_socket==arm.output_socket || link.to_node==id && link.to_socket==arm.condition_socket
        for entry in entries { remove=remove || link.from_node==entry || link.to_node==entry }; if remove { ordered_remove(&g.links,i) }
    }
    for i:=len(g.nodes)-1; i>=0; i-=1 { for entry in entries { if g.nodes[i].id==entry { ordered_remove(&g.nodes,i); break } } }
    for i:=len(g.scopes)-1; i>=0; i-=1 { if g.scopes[i].id==arm.scope || arm.condition_scope!=0 && g.scopes[i].id==arm.condition_scope { ordered_remove(&g.scopes,i) } }
    n=node_by_id(g,id); for i:=len(n.inputs)-1; i>=0; i-=1 { if n.inputs[i].id==arm.condition_socket { ordered_remove(&n.inputs,i) } }; for i:=len(n.outputs)-1; i>=0; i-=1 { if n.outputs[i].id==arm.output_socket { ordered_remove(&n.outputs,i) } }
    ordered_remove(&n.branch_arms,index); rename_branch_arms(g,id); return ""
}
remove_branch_elif :: proc(g:^Graph,id:Id,index:int) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch || index<=0 || index>=len(n.branch_arms) || n.branch_arms[index].condition_socket==0 { return "Select an Else If branch" }
    return remove_empty_branch_arm(g,id,index)
}
set_branch_else :: proc(p:^Project,g:^Graph,id:Id,enabled:bool) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,id); if n==nil || n.kind!=.Branch { return "Select an If / Else node" }; if branch_has_else(n)==enabled { return "" }
    index:=len(n.branch_arms)-1
    if !enabled {
        arm:=n.branch_arms[index]; if !branch_scope_is_empty(g,arm.scope) { return "Remove the nodes in this branch before removing the branch" }
        entry:=scope_by_id(g,arm.scope).entry
        for i:=len(g.links)-1;i>=0;i-=1 { if g.links[i].from_node==entry || g.links[i].to_node==entry { ordered_remove(&g.links,i) } }
        for i:=len(g.nodes)-1;i>=0;i-=1 { if g.nodes[i].id==entry { ordered_remove(&g.nodes,i) } }
        for i:=len(g.scopes)-1;i>=0;i-=1 { if g.scopes[i].id==arm.scope { ordered_remove(&g.scopes,i) } }
        n=node_by_id(g,id); n.branch_arms[index].scope=0; rename_branch_arms(g,id); return ""
    }
    scope:=create_scope(p,g,n.scope,id,"Else"); n=node_by_id(g,id)
    if index>=0 && n.branch_arms[index].condition_socket==0 { n.branch_arms[index].scope=scope }
    else { output:=add_socket(p,&n.outputs,"Else","",.Execution); append(&n.branch_arms,Branch_Arm{output_socket=output,scope=scope}) }
    rename_branch_arms(g,id); position_new_branch_arms(g,id); return ""
}
branch_validation_error :: proc(g:^Graph,n:^Node) -> string {
    if n==nil || n.kind!=.Branch || len(n.branch_arms)==0 { return "If / Else requires an If branch" }
    if n.body_scope!=n.branch_arms[0].scope || n.branch_arms[0].condition_socket==0 { return "Invalid If branch" }
    conditions:=len(n.branch_arms); if n.branch_arms[len(n.branch_arms)-1].condition_socket==0 { conditions-=1 }
    if branch_has_else(n) { if n.else_scope!=n.branch_arms[len(n.branch_arms)-1].scope { return "Invalid Else branch" } }
    else if n.else_scope!=0 { return "Invalid Else branch" }
    if len(n.inputs)!=conditions+1 || len(n.outputs)!=len(n.branch_arms) || n.inputs[0].kind!=.Execution || n.inputs[0].name!="exec" { return "If / Else requires exec and one condition/output per branch, without Then" }
    if n.branch_arms[len(n.branch_arms)-1].condition_socket!=0 { return "If / Else requires a False or Else output" }
    if n.join_node!=0 {
        target:=node_by_id(g,n.join_node); if target==nil || !within_scope(g,n.scope,target.scope) || target.id==n.id { return "Invalid branch continuation" }
        current:=n.scope
        for current!=target.scope {
            scope:=scope_by_id(g,current); if scope==nil { return "Invalid nested branch continuation" }
            owner:=node_by_id(g,scope.owner)
            if owner==nil || owner.kind!=.Branch || owner.join_node!=n.join_node { return "Nested branch continuation must match its enclosing branch" }
            current=scope.parent
        }
    }
    for arm,index in n.branch_arms {
        if arm.condition_socket==0 && index!=len(n.branch_arms)-1 { return "Else must be the final branch" }
        if arm.condition_socket!=0 { input:=socket_by_id(n,arm.condition_socket,false); if input==nil || input.kind!=.Value || input.type_name!="bool" { return "Branch conditions require bool inputs" } }
        s:=scope_by_id(g,arm.scope); output:=socket_by_id(n,arm.output_socket,true)
        if output==nil || output.kind!=.Execution { return "Invalid branch execution output" }
        if arm.scope!=0 && (s==nil || s.owner!=n.id || !within_scope(g,s.parent,n.scope)) { return "Invalid branch body" }
        if arm.scope==0 && arm.condition_socket!=0 { return "A conditional arm requires its lexical scope" }
        for previous in n.branch_arms[:index] { if previous.scope==arm.scope || previous.output_socket==arm.output_socket || arm.condition_socket!=0 && previous.condition_socket==arm.condition_socket { return "Branch arms require separate bodies and sockets" } }
        count:=0; for link in g.links { if !link.broken && link.from_node==n.id && link.from_socket==arm.output_socket { if !branch_arm_route(g,n,arm.output_socket,node_by_id(g,link.to_node),link.to_socket) { return "Branch output must enter its owned body" }; count+=1 } }
        if count>1 { return "Branch output has multiple execution successors" }
        if n.join_node!=0 && !branch_arm_finishes(g,n,index) { return "Every branch arm must reach the shared continuation or return" }
    }
    return ""
}

terminal_execution :: proc(kind:Node_Kind) -> bool { return kind==.Return || kind==.Continue || kind==.Break || kind==.Fallthrough }

branch_arm_finishes :: proc(g:^Graph,n:^Node,index:int,depth:=0) -> bool {
    if depth>len(g.nodes) { return false }
    current:=branch_arm_start(g,n,index); seen:=make(map[Id]bool,context.temp_allocator); defer delete(seen)
    for current!=0 {
        if current==n.join_node { return true }
        if seen[current] { return false }; seen[current]=true
        node:=node_by_id(g,current); if node==nil { return false }; if terminal_execution(node.kind) { return true }
        if is_branch_selector(node) && node.join_node==0 {
            for _,arm_index in node.branch_arms { if !branch_arm_finishes(g,node,arm_index,depth+1) { return false } }; return true
        }
        current=execution_next(g,current)
    }; return false
}

refresh_branch_joins :: proc(g:^Graph) {
    for &node in g.nodes { if !is_branch_selector(&node) || node.join_node==0 { continue }
        surviving:=false
        for link in g.links { if link.broken || link.to_node!=node.join_node { continue }
            choices:=execution_choices(g,link.from_node,link.from_socket)
            for choice in choices { if choice.branch==node.id { surviving=true; break } }; delete(choices)
            if surviving { break }
        }
        if !surviving { node.join_node=0 }
    }
}
disconnect_link :: proc(g:^Graph,id:Id) {
    if g.read_only { return }
    for link,index in g.links { if link.id==id { ordered_remove(&g.links,index); break } }
    refresh_branch_joins(g)
}

hidden_scope_entry :: proc(g:^Graph,n:^Node) -> bool {
    if n==nil || n.kind!=.Entry { return false }
    s:=scope_by_id(g,n.scope); if s==nil { return false }
    return branch_arm_for_scope(node_by_id(g,s.owner),s.id)>=0
}

branch_arm_start :: proc(g:^Graph,n:^Node,index:int) -> Id {
    if n==nil || index<0 || index>=len(n.branch_arms) { return 0 }
    for link in g.links { if !link.broken && link.from_node==n.id && link.from_socket==n.branch_arms[index].output_socket { return link.to_node } }
    return 0
}

scope_exec_start :: proc(g:^Graph,scope:Id) -> Id {
    s:=scope_by_id(g,scope); if s==nil { return 0 }
    owner:=node_by_id(g,s.owner)
    if index:=branch_arm_for_scope(owner,scope); index>=0 && owner.branch_arms[index].scope==scope {
        return branch_arm_start(g,owner,index)
    }
    if next:=outgoing_exec(g,s.entry); next!=nil { return next.to_node }; return 0
}

execution_next :: proc(g:^Graph,id:Id) -> Id {
    n:=node_by_id(g,id); if n==nil || terminal_execution(n.kind) { return 0 }; if is_branch_selector(n) || inline_loop(n) { return n.join_node }
    if next:=outgoing_exec(g,id); next!=nil { return next.to_node }; return 0
}

execution_node_can_enter_arm :: proc(g:^Graph,n:^Node) -> bool {
    if n==nil || n.kind==.Entry || n.kind==.Frame || is_branch_selector(n) || n.kind==.While || n.kind==.Range { return false }
    for link in g.links { if link.broken { continue }
        if link.from_node==n.id { return false }
        if link.to_node==n.id { if socket:=socket_by_id(n,link.to_socket,false); socket!=nil && socket.kind==.Execution { return false } }
    }
    if is_variable_declaration(n) { for other in g.nodes { if other.callee_id==n.id { return false } } }
    return true
}

// Find the innermost arm whose lexical boundary this edge exits. Loop bodies
// cannot exit through an arbitrary wire; loop iteration remains structured.
execution_exit_branch :: proc(g:^Graph,scope,target_scope:Id) -> Id {
    current:=scope
    for _ in 0..<len(g.scopes)+1 {
        s:=scope_by_id(g,current); if s==nil || s.parent==0 { return 0 }
        owner:=node_by_id(g,s.owner)
        if owner!=nil {
            if branch_arm_for_scope(owner,current)<0 { return 0 }
            for arm in owner.branch_arms { if arm.scope==current && within_scope(g,owner.scope,target_scope) { return owner.id } }
        }
        current=s.parent
    }; return 0
}

execution_route_error :: proc(g:^Graph,from_node,from_socket,to_node,to_socket:Id) -> string {
    a,b:=node_by_id(g,from_node),node_by_id(g,to_node); if a==nil || b==nil { return "Execution node is missing" }
    if hidden_scope_entry(g,b) { return "Branch outputs connect directly to statements, not internal scope entries" }
    if index:=branch_arm_for_output(a,from_socket); index>=0 {
        arm:=a.branch_arms[index]
        if arm.scope!=0 && b.scope==arm.scope { return "" }
        if arm.scope!=0 && b.scope==a.scope && b.id!=a.join_node && execution_node_can_enter_arm(g,b) { return "" }
        if within_scope(g,a.scope,b.scope) && (a.join_node==0 || a.join_node==b.id) { return "" }
        return "Branch output must enter its own arm or the shared continuation"
    }
    if a.scope==b.scope { return "" }
    owner:=execution_exit_branch(g,a.scope,b.scope); if owner==0 { return "Execution cannot cross structured scopes" }
    branch:=node_by_id(g,owner); if branch.join_node!=0 && branch.join_node!=b.id { return "Branch exits must share one continuation" }
    current:=branch.scope
    for current!=b.scope {
        s:=scope_by_id(g,current); if s==nil || s.parent==0 { return "Execution cannot escape this branch" }
        enclosing:=node_by_id(g,s.owner)
        if enclosing!=nil && branch_arm_for_scope(enclosing,current)<0 { return "Execution cannot leave a structured body" }
        if enclosing!=nil && enclosing.join_node!=0 && enclosing.join_node!=b.id { return "Nested branch exits must match the enclosing continuation" }
        current=s.parent
    }
    return ""
}

Execution_Choice :: struct { branch:Id, arm:int }
execution_choices :: proc(g:^Graph,node,socket:Id) -> [dynamic]Execution_Choice {
    result:[dynamic]Execution_Choice; result.allocator=context.temp_allocator
    n:=node_by_id(g,node); if n==nil { return result }
    if index:=branch_arm_for_output(n,socket); index>=0 { append(&result,Execution_Choice{n.id,index}) }
    current:=n.scope
    for _ in 0..<len(g.scopes)+1 {
        s:=scope_by_id(g,current); if s==nil { break }
        owner:=node_by_id(g,s.owner)
        if index:=branch_arm_for_scope(owner,current); index>=0 && owner.branch_arms[index].scope==current { append(&result,Execution_Choice{owner.id,index}) }
        if s.parent==0 { break }; current=s.parent
    }; return result
}
execution_paths_exclusive :: proc(g:^Graph,a_node,a_socket,b_node,b_socket:Id) -> bool {
    a:=execution_choices(g,a_node,a_socket); b:=execution_choices(g,b_node,b_socket); defer delete(a); defer delete(b)
    for left in a { for right in b { if left.branch==right.branch && left.arm!=right.arm { return true } } }; return false
}
execution_additional_input_valid :: proc(g:^Graph,from_node,from_socket,to_node,to_socket:Id) -> bool {
    for link in g.links { if link.broken || link.to_node!=to_node || link.to_socket!=to_socket { continue }
        if !execution_paths_exclusive(g,from_node,from_socket,link.from_node,link.from_socket) { return false }
    }; return true
}
execution_join_input_valid :: proc(g:^Graph,node,socket:Id) -> bool {
    for link,index in g.links { if link.broken || link.to_node!=node || link.to_socket!=socket { continue }
        for other in g.links[index+1:] { if other.broken || other.to_node!=node || other.to_socket!=socket { continue }
            if !execution_paths_exclusive(g,link.from_node,link.from_socket,other.from_node,other.from_socket) { return false }
        }
    }; return true
}

append_execution_edge :: proc(p:^Project,g:^Graph,from,output,target:Id) -> string {
    if target==0 { return "" }
    a,b:=node_by_id(g,from),node_by_id(g,target); if a==nil || b==nil { return "Execution node is missing" }
    input:Id; for socket in b.inputs { if socket.kind==.Execution { input=socket.id; break } }; if input==0 { return "Continuation requires an execution input" }
    for link in g.links { if !link.broken && link.from_node==from && link.from_socket==output {
        if link.to_node==target && link.to_socket==input { return "" }; return "Execution output already connected"
    } }
    if !execution_additional_input_valid(g,from,output,target,input) { return "Only mutually exclusive branch paths may share an execution input" }
    append(&g.links,Link{id=new_id(p),from_node=from,from_socket=output,to_node=target,to_socket=input}); return ""
}

branch_set_join :: proc(p:^Project,g:^Graph,branch,target:Id) -> string {
    if g.read_only { return "Source graphs are read-only" }
    previous:=make(map[Id]Id,context.temp_allocator); defer delete(previous)
    for &node in g.nodes { if is_branch_selector(&node) { previous[node.id]=node.join_node } }
    link_count:=len(g.links)
    active:=make(map[Id]bool,context.temp_allocator); defer delete(active)
    err:=branch_set_join_internal(p,g,branch,target,active)
    if err!="" { resize(&g.links,link_count); for &node in g.nodes { if is_branch_selector(&node) { node.join_node=previous[node.id] } } }
    return err
}
branch_set_join_internal :: proc(p:^Project,g:^Graph,id,target:Id,active:map[Id]bool) -> string {
    n:=node_by_id(g,id); if !is_branch_selector(n) { return "Select a branch node" }
    task_active:=active
    if task_active[id] { return "" }; task_active[id]=true; defer delete_key(&task_active,id)
    if target==0 { n.join_node=0; return "" }
    continuation:=node_by_id(g,target)
    if continuation==nil || !within_scope(g,n.scope,continuation.scope) || id==target || path_exists(g,target,id,.Execution) { return "Invalid branch continuation" }
    if n.join_node!=0 && n.join_node!=target { return "Branch exits already use another continuation" }
    has_input:=false; for socket in continuation.inputs { if socket.kind==.Execution { has_input=true } }; if !has_input { return "Continuation requires an execution input" }
    n.join_node=target
    if n.scope!=continuation.scope {
        if enclosing:=execution_exit_branch(g,n.scope,continuation.scope); enclosing!=0 && enclosing!=id {
            if err:=branch_set_join_internal(p,g,enclosing,target,active); err!="" { return err }
        } else { return "Nested continuation must belong to an enclosing branch" }
    }
    for arm,index in n.branch_arms {
        current:=branch_arm_start(g,n,index)
        if current==0 { if err:=append_execution_edge(p,g,id,arm.output_socket,target); err!="" { return err }; continue }
        seen:=make(map[Id]bool,context.temp_allocator); defer delete(seen)
        for current!=0 && current!=target {
            if seen[current] { return "Branch arm contains an execution cycle" }; seen[current]=true
            statement:=node_by_id(g,current); if statement==nil { return "Branch arm contains a missing statement" }
            if terminal_execution(statement.kind) { break }
            if is_branch_selector(statement) && statement.join_node==0 {
                if err:=branch_set_join_internal(p,g,current,target,active); err!="" { return err }; break
            }
            next:=execution_next(g,current)
            if next==0 {
                output:Id; for socket in statement.outputs { if socket.kind==.Execution { output=socket.id; break } }
                if output!=0 { if err:=append_execution_edge(p,g,current,output,target); err!="" { return err } }; break
            }
            if next!=target && node_by_id(g,next)!=nil && !within_scope(g,node_by_id(g,next).scope,arm.scope) { return "Arm exits do not match the shared continuation" }
            current=next
        }
    }; return ""
}
