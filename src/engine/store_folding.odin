package engine

FOLDED_STORE_ROW_HEIGHT :: f32(32)

// Folding is a display projection. The Store statements and all original
// sockets/links retain their identities and execution positions.
call_store_candidates :: proc(g:^Graph,call:^Node) -> [dynamic]Id {
    result:=make([dynamic]Id,context.temp_allocator)
    if call==nil || call.kind!=.Call { return result }
    current:=execution_next(g,call.id)
    for step:=0; current!=0 && step<len(g.nodes); step+=1 {
        store:=node_by_id(g,current)
        if !is_store_node(store) || store.scope!=call.scope { break }
        direct:=false; valid:=true
        for socket in store.inputs { if socket.kind==.Value {
            link:=incoming(g,store.id,socket.id)
            if link==nil || link.from_node!=call.id { valid=false; break }
            source:=socket_by_id(call,link.from_socket,true)
            if source==nil || source.kind!=.Value { valid=false; break }
            direct=true
        } }
        if !valid || !direct { break }
        append(&result,current); current=execution_next(g,current)
    }
    return result
}

folded_call_stores :: proc(g:^Graph,call:^Node) -> [dynamic]Id {
    if call==nil || call.stores_expanded { return make([dynamic]Id,context.temp_allocator) }
    return call_store_candidates(g,call)
}

call_store_owner :: proc(g:^Graph,id:Id) -> Id {
    store:=node_by_id(g,id); if !is_store_node(store) { return 0 }
    for socket in store.inputs { if socket.kind==.Value {
        link:=incoming(g,id,socket.id); if link==nil { return 0 }
        call:=node_by_id(g,link.from_node); if call==nil || call.kind!=.Call || call.scope!=store.scope { return 0 }
        for candidate in call_store_candidates(g,call) { if candidate==id { return call.id } }
        return 0
    } }
    return 0
}

folded_store_owner :: proc(g:^Graph,id:Id) -> Id {
    owner:=call_store_owner(g,id); call:=node_by_id(g,owner)
    if call==nil || call.stores_expanded { return 0 }; return owner
}

folded_call_last :: proc(g:^Graph,call:^Node) -> Id {
    stores:=folded_call_stores(g,call); if len(stores)==0 { if call==nil { return 0 }; return call.id }
    return stores[len(stores)-1]
}

flow_node_visible :: proc(g:^Graph,n:^Node) -> bool {
    return n!=nil && !hidden_scope_entry(g,n) && folded_store_owner(g,n.id)==0
}

flow_display_node_height :: proc(g:^Graph,n:^Node) -> f32 {
    height:=flow_layout_node_height(n)
    if n!=nil && !n.collapsed { height+=f32(len(folded_call_stores(g,n)))*FOLDED_STORE_ROW_HEIGHT }
    return height
}

execution_output_socket :: proc(n:^Node) -> Id {
    if n!=nil { for socket in n.outputs { if socket.kind==.Execution && socket.name=="then" { return socket.id } } }
    return 0
}

// The displayed Call.then is the continuation after every attached write.
flow_socket_endpoint :: proc(g:^Graph,node,socket:Id,output:bool) -> (Id,Id) {
    n:=node_by_id(g,node); s:=socket_by_id(n,socket,output)
    if output && n!=nil && n.kind==.Call && s!=nil && s.kind==.Execution {
        last:=folded_call_last(g,n)
        if last!=n.id { return last,execution_output_socket(node_by_id(g,last)) }
    }
    return node,socket
}

folded_internal_link :: proc(g:^Graph,link:Link) -> bool {
    owner:=folded_store_owner(g,link.to_node)
    return owner!=0 && (link.from_node==owner || folded_store_owner(g,link.from_node)==owner)
}
