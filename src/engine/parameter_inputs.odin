package engine

// Nearby parameter uses share the procedure Inputs card. Distant uses retain
// a local Read, so a long procedure does not acquire wires across its canvas.
// Decide from the first complete layout, then compact the result once; removing
// one Read must not pull another use inside the threshold on a later pass.
PARAMETER_INPUT_DIRECT_COLUMNS :: f32(2)

parameter_projection_socket_y :: proc(node:^Node,socket:Id,output:bool) -> f32 {
    if node==nil { return 0 }
    if node.collapsed { return node.position[1]+17 }
    list:=node.inputs[:]; if output { list=node.outputs[:] }
    for item,index in list { if item.id==socket { return node.position[1]+flow_node_socket_offset(node)+f32(index)*24 } }
    return node.position[1]+flow_layout_node_height(node)/2
}

project_near_parameter_inputs :: proc(g:^Graph) -> bool {
    if g==nil || !g.read_only { return false }
    root:=scope_by_id(g,g.root_scope); if root==nil { return false }
    nodes:=make(map[Id]^Node,context.temp_allocator); defer delete(nodes)
    entries:=make(map[Id]bool,context.temp_allocator); defer delete(entries)
    candidates:=make(map[Id]Id,context.temp_allocator); defer delete(candidates)
    retained:=make(map[Id]bool,context.temp_allocator); defer delete(retained)
    for &node in g.nodes { nodes[node.id]=&node }
    entries[root.entry]=true
    for scope in g.scopes {
        if owner:=nodes[scope.owner]; owner!=nil && owner.kind==.ProcedureLiteral { entries[scope.entry]=true }
    }
    for &node in g.nodes {
        if node.kind!=.Read || node.read_address || !entries[node.callee_id] || node.operation=="Named result reference" { continue }
        entry:=nodes[node.callee_id]
        if entry==nil || !flow_scope_visible(g,node.scope,entry.scope,true) { continue }
        for output in entry.outputs {
            if output.kind==.Value && output.name==node.name && output.type_name==node.type_name { candidates[node.id]=output.id; break }
        }
    }
    changed:=false
    maximum_distance:=(SOURCE_NODE_WIDTH+80)*PARAMETER_INPUT_DIRECT_COLUMNS
    for &link in g.links {
        parameter_socket,candidate:=candidates[link.from_node]; if !candidate { continue }
        // A parameter Read cannot supply a folded direct-call result row.
        // Resolve through the existing index rather than scanning the graph
        // again for every repeated parameter use in a large procedure.
        source,target:=nodes[link.from_node],nodes[link.to_node]
        entry:=nodes[source.callee_id]
        output:=socket_by_id(source,link.from_socket,true)
        distance,vertical:=f32(0),f32(0)
        if target!=nil {
            distance=target.position[0]-(entry.position[0]+flow_node_width(g,entry))
            vertical=parameter_projection_socket_y(target,link.to_socket,false)-parameter_projection_socket_y(entry,parameter_socket,true)
            if vertical<0 { vertical= -vertical }
        }
        if link.broken || output==nil || output.kind!=.Value || target==nil || !flow_scope_visible(g,target.scope,entry.scope,true) || target.position[0]<entry.position[0] || distance>maximum_distance || vertical>maximum_distance {
            retained[link.from_node]=true; continue
        }
        link.from_node=entry.id; link.from_socket=parameter_socket; changed=true
    }
    // An identifier use normally owns one Read and one outgoing wire. Handle
    // shared Reads too: one distant consumer keeps its local card after nearby
    // consumers have been rewired. Remove unconsumed parameter Reads as well.
    for i:=len(g.nodes)-1;i>=0;i-=1 {
        id:=g.nodes[i].id
        if _,candidate:=candidates[id]; candidate && !retained[id] { ordered_remove(&g.nodes,i); changed=true }
    }
    return changed
}
