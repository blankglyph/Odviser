package main

import e "../engine"

Canvas_Socket_Key :: struct { node,socket:e.Id }
Canvas_Store_Range :: struct { start,count:int }

// These indexes live only during a canvas drawing or node-controls pass. The
// editor may replace a graph or change its topology between those passes.
Canvas_Cache :: struct {
    active:bool,
    graph:^e.Graph,
    graph_id,view_scope,editor_scope:e.Id,
    relationships:bool,
    node_data,link_data,scope_data:rawptr,
    node_count,link_count,scope_count:int,
    nodes:map[e.Id]^e.Node,
    visible_scopes:map[e.Id]bool,
    hidden_entries:map[e.Id]bool,
    linked_inputs:map[Canvas_Socket_Key]bool,
    folded_owners:map[e.Id]e.Id,
    folded_rows:map[e.Id]int,
    folded_ranges:map[e.Id]Canvas_Store_Range,
    folded_ids:[dynamic]e.Id,
}

canvas_cache_matches :: proc(a:^Editor,g:^e.Graph) -> bool {
    c:=&a.canvas_cache
    return c.active && g!=nil && c.graph==g && c.graph_id==g.id && c.editor_scope==a.scope && c.relationships==relation_view(a) &&
        c.node_count==len(g.nodes) && c.link_count==len(g.links) && c.scope_count==len(g.scopes) &&
        c.node_data==rawptr(raw_data(g.nodes)) && c.link_data==rawptr(raw_data(g.links)) && c.scope_data==rawptr(raw_data(g.scopes))
}

canvas_cache_build :: proc(g:^e.Graph,view_scope:e.Id,relationships:bool) -> Canvas_Cache {
    c:=Canvas_Cache{active=true,graph=g,graph_id=g.id,view_scope=view_scope,relationships=relationships,
        node_data=rawptr(raw_data(g.nodes)),link_data=rawptr(raw_data(g.links)),scope_data=rawptr(raw_data(g.scopes)),
        node_count=len(g.nodes),link_count=len(g.links),scope_count=len(g.scopes)}
    c.nodes=make(map[e.Id]^e.Node,len(g.nodes),context.temp_allocator)
    c.visible_scopes=make(map[e.Id]bool,len(g.scopes)+1,context.temp_allocator)
    c.hidden_entries=make(map[e.Id]bool,context.temp_allocator)
    c.linked_inputs=make(map[Canvas_Socket_Key]bool,len(g.links),context.temp_allocator)
    c.folded_owners=make(map[e.Id]e.Id,context.temp_allocator)
    c.folded_rows=make(map[e.Id]int,context.temp_allocator)
    c.folded_ranges=make(map[e.Id]Canvas_Store_Range,context.temp_allocator)
    c.folded_ids=make([dynamic]e.Id,0,len(g.nodes),context.temp_allocator)
    for &n in g.nodes {
        if _,duplicate:=c.nodes[n.id]; duplicate { c.active=false; return c }
        c.nodes[n.id]=&n
    }
    for link in g.links { c.linked_inputs[{link.to_node,link.to_socket}]=true }
    c.visible_scopes[view_scope]=true
    if relationships { return c }

    scopes:=make(map[e.Id]^e.Scope,len(g.scopes),context.temp_allocator)
    parents:=make(map[e.Id]e.Id,len(g.scopes),context.temp_allocator)
    states:=make(map[e.Id]u8,len(g.scopes)+1,context.temp_allocator)
    states[view_scope]=2
    for &scope in g.scopes {
        if _,duplicate:=scopes[scope.id]; duplicate { c.active=false; return c }
        scopes[scope.id]=&scope
    }
    for scope in g.scopes {
        owner:=c.nodes[scope.owner]
        if e.branch_arm_for_scope(owner,scope.id)>=0 && !owner.collapsed { parents[scope.id]=scope.parent }
    }
    path:=make([dynamic]e.Id,context.temp_allocator)
    for scope in g.scopes {
        current:=scope.id; clear(&path); visible:=false
        for current!=0 {
            if states[current]==2 { visible=c.visible_scopes[current]; break }
            if states[current]==1 { break }
            states[current]=1; append(&path,current)
            current=parents[current]
        }
        for id in path { c.visible_scopes[id]=visible; states[id]=2 }
    }
    for n in g.nodes { if n.kind==.Entry {
        scope:=scopes[n.scope]
        if scope!=nil { c.hidden_entries[n.id]=e.branch_arm_for_scope(c.nodes[scope.owner],scope.id)>=0 }
    } }

    incoming:=make(map[Canvas_Socket_Key]^e.Link,len(g.links),context.temp_allocator)
    outputs:=make(map[Canvas_Socket_Key]^e.Socket,context.temp_allocator)
    next:=make(map[e.Id]e.Id,len(g.nodes),context.temp_allocator)
    for &n in g.nodes { for &socket in n.outputs {
        key:=Canvas_Socket_Key{n.id,socket.id}
        if _,duplicate:=outputs[key]; duplicate { c.active=false; return c }
        outputs[key]=&socket
    } }
    for &link in g.links {
        if link.broken { continue }
        key:=Canvas_Socket_Key{link.to_node,link.to_socket}
        if _,found:=incoming[key]; !found { incoming[key]=&link }
        source:=c.nodes[link.from_node]; socket:=outputs[{link.from_node,link.from_socket}]
        if link.loop_back || !e.sequential_execution_socket(source,socket) { continue }
        if _,found:=next[source.id]; !found { next[source.id]=link.to_node }
    }
    for &call in g.nodes {
        if call.kind!=.Call || call.stores_expanded { continue }
        start:=len(c.folded_ids); current:=next[call.id]
        for step:=0;current!=0 && step<len(g.nodes);step+=1 {
            store:=c.nodes[current]
            if !e.is_store_node(store) || store.scope!=call.scope { break }
            direct:=false; valid:=true
            for socket in store.inputs { if socket.kind==.Value {
                link:=incoming[{store.id,socket.id}]
                if link==nil || link.from_node!=call.id { valid=false; break }
                output:=outputs[{call.id,link.from_socket}]
                if output==nil || output.kind!=.Value { valid=false; break }
                direct=true
            } }
            if !valid || !direct { break }
            if _,found:=c.folded_owners[current]; !found { c.folded_owners[current]=call.id; c.folded_rows[current]=len(c.folded_ids)-start }
            append(&c.folded_ids,current); current=next[current]
        }
        if count:=len(c.folded_ids)-start; count>0 { c.folded_ranges[call.id]={start,count} }
    }
    return c
}

canvas_cache_prepare :: proc(a:^Editor,g:^e.Graph) {
    if g!=nil { a.canvas_cache=canvas_cache_build(g,current_scope(a,g),relation_view(a)); a.canvas_cache.editor_scope=a.scope }
}
canvas_cache_invalidate :: proc(a:^Editor) { a.canvas_cache.active=false }

canvas_node_by_id :: proc(a:^Editor,g:^e.Graph,id:e.Id) -> ^e.Node {
    if canvas_cache_matches(a,g) { return a.canvas_cache.nodes[id] }
    return e.node_by_id(g,id)
}
canvas_folded_owner :: proc(a:^Editor,g:^e.Graph,id:e.Id) -> e.Id {
    if canvas_cache_matches(a,g) { return a.canvas_cache.folded_owners[id] }
    return e.folded_store_owner(g,id)
}
canvas_folded_stores :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> []e.Id {
    if n==nil { return nil }
    if canvas_cache_matches(a,g) { r:=a.canvas_cache.folded_ranges[n.id]; return a.canvas_cache.folded_ids[r.start:r.start+r.count] }
    ids:=e.folded_call_stores(g,n); return ids[:]
}
canvas_hidden_entry :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> bool {
    if n==nil { return false }
    if canvas_cache_matches(a,g) { return a.canvas_cache.hidden_entries[n.id] }
    return e.hidden_scope_entry(g,n)
}
canvas_folded_link :: proc(a:^Editor,g:^e.Graph,l:e.Link) -> bool {
    owner:=canvas_folded_owner(a,g,l.to_node)
    return owner!=0 && (l.from_node==owner || canvas_folded_owner(a,g,l.from_node)==owner)
}
