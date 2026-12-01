package engine

import "core:strings"
import tokenizer "core:odin/tokenizer"

is_variable_node :: proc(n:^Node) -> bool { return is_variable_declaration(n) || n!=nil && (n.kind==.Read || n.kind==.Assign) }

variable_name_error :: proc(n:^Node) -> string {
    if !is_variable_node(n) { return "Select a Declare, Store, or Read node" }
    if n.name=="_" { return "A variable needs a readable name; '_' discards a value" }
    if !valid_identifier(n.name) { return "Enter an Odin variable name" }
    tok:tokenizer.Tokenizer; tokenizer.init(&tok,n.name,"variable-name"); token:=tokenizer.scan(&tok)
    if token.kind!=.Ident { return "An Odin keyword cannot be a variable name" }
    return ""
}

// Disconnected references have no execution point. Resolve only a unique
// declaration in the nearest lexical scope; never rename a shadowed local.
variable_scope_binding :: proc(g:^Graph,scope:Id,name:string) -> Id {
    current:=scope
    for _ in 0..<len(g.scopes)+1 {
        if current==0 { break }; s:=scope_by_id(g,current); if s==nil { break }
        found:Id
        for &n in g.nodes { if n.scope==current && is_variable_declaration(&n) && n.name==name { if found!=0 { return 0 }; found=n.id } }
        if found!=0 { return found }
        owner:=node_by_id(g,s.owner); if owner!=nil && owner.kind==.Range && owner.body_scope==current && owner.name==name { return owner.id }
        if current==g.root_scope { for param in g.params { if param.name==name { return s.entry } } }
        current=s.parent
    }; return 0
}

Variable_Name_Usage :: struct {
    graph:^Graph,
    bindings:map[string]Id,
    references:map[Id]Id,
    ambiguous:map[Id]bool,
    ambiguous_scope:map[Id]bool,
    expression_active:map[Id]bool,
    available,executed,done:map[Id]bool,
}

variable_reference :: proc(state:^Variable_Name_Usage,node,binding:Id) {
    old,seen:=state.references[node]
    if seen && old!=binding {
        state.ambiguous[node]=true
        previous:=node_by_id(state.graph,old); current:=node_by_id(state.graph,binding)
        // A Read reused across lexical shadows (or before its declaration)
        // cannot identify one Store, even if it retains a previous binding ID.
        if !is_variable_declaration(previous) || !is_variable_declaration(current) || previous.scope!=current.scope { state.ambiguous_scope[node]=true }
    }
    state.references[node]=binding
}

variable_expression_usage :: proc(state:^Variable_Name_Usage,id:Id,depth:=0) {
    if depth>len(state.graph.nodes) || state.expression_active[id] { return }
    n:=node_by_id(state.graph,id); if n==nil { return }
    if n.kind==.Read { variable_reference(state,n.id,state.bindings[n.name]); return }
    // A procedure result and loop index were evaluated at their execution point.
    if n.kind==.Call || n.kind==.Range || n.kind==.Entry || is_variable_declaration(n) || n.kind==.Assign { return }
    state.expression_active[id]=true; defer delete_key(&state.expression_active,id)
    for socket in n.inputs { if socket.kind==.Value { if link:=incoming(state.graph,n.id,socket.id); link!=nil { variable_expression_usage(state,link.from_node,depth+1) } } }
}

variable_scope_usage :: proc(state:^Variable_Name_Usage,scope:Id,depth:=0,stop:Id=0) {
    if depth>len(state.graph.scopes) { return }; s:=scope_by_id(state.graph,scope); if s==nil { return }
    state.executed[s.entry]=true
    next:=scope_exec_start(state.graph,scope)
    visited:=make(map[Id]bool,context.temp_allocator); defer delete(visited)
    for next!=0 && next!=stop {
        n:=node_by_id(state.graph,next); if n==nil || n.scope!=scope || visited[n.id] { break }; visited[n.id]=true
        // Every RHS in a simultaneous declaration/assignment sees the binding
        // environment from before the statement, including lexical shadows.
        if is_store_statement(n) && n.assignment_group!=0 {
            members:[dynamic]Id; defer delete(members)
            current:=n.id
            for _ in 0..<len(state.graph.nodes)+1 {
                member:=node_by_id(state.graph,current)
                if !is_store_statement(member) || member.scope!=scope || member.assignment_group!=n.assignment_group { break }
                append(&members,current)
                if member.kind==.Assign { variable_reference(state,current,state.bindings[member.name]) }
                for socket in member.inputs { if socket.kind==.Value { if link:=incoming(state.graph,current,socket.id); link!=nil { variable_expression_usage(state,link.from_node) } } }
                current=execution_next(state.graph,current)
            }
            for id in members {
                member:=node_by_id(state.graph,id); if is_variable_declaration(member) { state.bindings[member.name]=id; state.available[id]=true }
                state.done[id]=true; state.executed[id]=true; visited[id]=true
            }
            next=current; continue
        }
        if n.kind==.Assign { variable_reference(state,n.id,state.bindings[n.name]) }
        for socket in n.inputs { if socket.kind==.Value { if link:=incoming(state.graph,n.id,socket.id); link!=nil { variable_expression_usage(state,link.from_node) } } }
        if is_branch_selector(n) || n.kind==.While || n.kind==.Range {
            children:[dynamic]Id; defer delete(children)
            if is_branch_selector(n) { for arm in n.branch_arms { append(&children,arm.scope) } }
            else { append(&children,n.body_scope,n.else_scope) }
            for child in children {
                if child==0 { continue }
                parent:=state.bindings; state.bindings=copy_variable_bindings(parent)
                available,executed,done:=state.available,state.executed,state.done
                state.available=copy_available(available); state.executed=copy_available(executed); state.done=copy_available(done)
                if n.kind==.Range { state.bindings[n.name]=n.id; state.available[n.id]=true }
                child_stop:Id; if is_branch_selector(n) { child_stop=n.join_node }
                variable_scope_usage(state,child,depth+1,child_stop)
                delete(state.bindings); state.bindings=parent
                delete(state.available); delete(state.executed); delete(state.done); state.available=available; state.executed=executed; state.done=done
            }
        }
        if n.kind==.Return { break }
        if n.kind==.Call { state.available[n.id]=true }
        if n.kind==.Declare || n.kind==.Variable { state.bindings[n.name]=n.id; state.available[n.id]=true }
        if is_store_node(n) { state.done[n.id]=true }
        state.executed[n.id]=true; next=execution_next(state.graph,n.id)
    }
}

variable_name_usage :: proc(g:^Graph) -> Variable_Name_Usage {
    state:=Variable_Name_Usage{graph=g,bindings=make(map[string]Id,context.temp_allocator),references=make(map[Id]Id,context.temp_allocator),ambiguous=make(map[Id]bool,context.temp_allocator),ambiguous_scope=make(map[Id]bool,context.temp_allocator),expression_active=make(map[Id]bool,context.temp_allocator),available=make(map[Id]bool,context.temp_allocator),executed=make(map[Id]bool,context.temp_allocator),done=make(map[Id]bool,context.temp_allocator)}
    root:=scope_by_id(g,g.root_scope); if root!=nil { for param in g.params { state.bindings[param.name]=root.entry }; variable_scope_usage(&state,g.root_scope) }
    return state
}

variable_reference_binding :: proc(state:^Variable_Name_Usage,n:^Node) -> Id {
    target:=node_by_id(state.graph,n.callee_id)
    if is_variable_declaration(target) && target.name==n.name && within_scope(state.graph,n.scope,target.scope) {
        // Typing through another Store's name temporarily makes name lookup
        // ambiguous. Keep this use's explicit identity until the draft is fixed.
        // Reuse across actual lexical shadows still has no single binding.
        if !state.ambiguous_scope[n.id] {
            for &declaration in state.graph.nodes {
                if declaration.id!=target.id && is_variable_declaration(&declaration) && declaration.scope==target.scope && declaration.name==target.name { return target.id }
            }
        }
    }
    if state.ambiguous[n.id] { return 0 }
    if binding,used:=state.references[n.id]; used { return binding }
    if is_variable_declaration(target) && target.name==n.name && within_scope(state.graph,n.scope,target.scope) { return target.id }
    return variable_scope_binding(state.graph,n.scope,n.name)
}

// Store edits rename its declaration and only the references bound to it.
// Read/assignment edits select a different name for that one use. Raw drafts are
// persisted, including invalid names, so generation cannot use an older value.
record_variable_name :: proc(g:^Graph,node_id:Id,value:string) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,node_id); if !is_variable_node(n) { return "Select a Declare, Store, or Read node" }
    if is_variable_declaration(n) {
        state:=variable_name_usage(g)
        defer { delete(state.bindings); delete(state.references); delete(state.ambiguous); delete(state.ambiguous_scope); delete(state.expression_active); delete(state.available); delete(state.executed); delete(state.done) }
        for &reference in g.nodes {
            if reference.kind!=.Read && reference.kind!=.Assign { continue }
            if variable_reference_binding(&state,&reference)!=node_id { continue }
            reference.name=strings.clone(value); reference.callee_id=node_id
        }
        n.name=strings.clone(value)
    } else {
        n.name=strings.clone(value); n.callee_id=0
        state:=variable_name_usage(g); n.callee_id=variable_reference_binding(&state,n)
        delete(state.bindings); delete(state.references); delete(state.ambiguous); delete(state.ambiguous_scope); delete(state.expression_active); delete(state.available); delete(state.executed); delete(state.done)
        sync_variable_reference_type(g,n,node_by_id(g,n.callee_id))
        if n.kind==.Read { sync_read_output(g,n) }
    }
    refresh_variable_links(g)
    return variable_name_error(n)
}
