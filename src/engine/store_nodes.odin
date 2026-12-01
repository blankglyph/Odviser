package engine

is_store_node :: proc(n:^Node) -> bool { return n!=nil && (n.kind==.Variable || n.kind==.Assign) }

// A new empty, unused card can remain on the canvas while it is being authored.
// Defaults, wires, or actual name consumers make a Store active.
store_is_active :: proc(g:^Graph,n:^Node) -> bool {
    for s in n.inputs { if s.kind==.Value && (s.has_default || incoming(g,n.id,s.id)!=nil) { return true } }
    for l in g.links { if !l.broken && l.from_node==n.id { return true } }
    if n.kind==.Variable {
        for reference in g.nodes { if reference.kind!=.Read || reference.name!=n.name || !within_scope(g,reference.scope,n.scope) { continue }
            for l in g.links { if !l.broken && l.from_node==reference.id { return true } }
        }
    }; return false
}

copy_variable_bindings :: proc(m:map[string]Id) -> map[string]Id {
    result:=make(map[string]Id); for name,id in m { result[name]=id }; return result
}

// Validate a decoded project and keep next_id above every persisted identity,
// so hand-edited or merged JSON cannot hand out an existing ID again.
normalize_project :: proc(p:^Project) -> bool {
    if p.version!=FORMAT_VERSION { return false }
    maximum:=Id(0)
    for &graph in p.graphs {
        if graph.zoom<=0 { graph.zoom=1 }
        maximum=max(maximum,graph.id,graph.root_scope)
        for scope in graph.scopes { maximum=max(maximum,scope.id) }
        for parameter in graph.params { maximum=max(maximum,parameter.id) }; for result in graph.results { maximum=max(maximum,result.id) }
        for node in graph.nodes {
            maximum=max(maximum,node.id,node.assignment_group)
            for socket in node.inputs { maximum=max(maximum,socket.id) }; for socket in node.outputs { maximum=max(maximum,socket.id) }
            for socket in node.archived_operator_inputs { maximum=max(maximum,socket.id) }; for link in node.operator_hidden_links { maximum=max(maximum,link.id) }
        }
        for link in graph.links { maximum=max(maximum,link.id) }
    }
    for declaration in p.types { maximum=max(maximum,declaration.id); for field in declaration.fields { maximum=max(maximum,field.id) } }
    p.next_id=max(p.next_id,maximum+1)
    return true
}
