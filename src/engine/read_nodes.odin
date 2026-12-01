package engine

import "core:strings"

read_output_type :: proc(n:^Node) -> string {
    if n==nil { return "?" }
    if n.kind==.Read && n.read_address { return cat("^",n.type_name) }
    return n.type_name
}

read_binding :: proc(g:^Graph,n:^Node) -> Id {
    state:=variable_name_usage(g)
    defer { delete(state.bindings); delete(state.references); delete(state.ambiguous); delete(state.ambiguous_scope); delete(state.expression_active); delete(state.available); delete(state.executed); delete(state.done) }
    return variable_reference_binding(&state,n)
}

// Parameters and numeric loop indices are immutable Odin values. A local Store
// or Declare owns addressable storage; a pointer stored there has address type ^^T.
read_address_error :: proc(g:^Graph,n:^Node) -> string {
    if g==nil || n==nil || n.kind!=.Read { return "Select a Read node" }
    if err:=variable_name_error(n); err!="" { return err }
    binding:=node_by_id(g,read_binding(g,n))
    if binding==nil { return "Select a local variable with addressable storage" }
    if binding.kind==.Entry { return "Procedure parameters do not have addressable storage in Odin; store the value in a local variable first" }
    if binding.kind==.Range { return "Loop indices do not have addressable storage; store the value in a local variable first" }
    if !is_variable_declaration(binding) { return "The selected value does not have addressable storage" }
    if binding.kind==.Declare { if err:=declaration_type_error(binding); err!="" { return err } }
    return ""
}

sync_read_output :: proc(g:^Graph,n:^Node) {
    if g==nil || n==nil || n.kind!=.Read { return }
    name:="value"; if n.read_address { name="address" }
    for &output in n.outputs { if output.kind==.Value { output.name=strings.clone(name); output.type_name=strings.clone(read_output_type(n)) } }
    // Retain wires while a different output type is selected. Toggling back
    // repairs compatible wires, while invalid connections remain visible.
    for &link in g.links { if link.from_node!=n.id && link.to_node!=n.id { continue }
        link.broken=true
        link.broken=connection_error(g,link.from_node,link.from_socket,link.to_node,link.to_socket)!=""
    }
}

set_read_address :: proc(g:^Graph,node_id:Id,enabled:bool) -> string {
    if g==nil { return "Open an authored graph" }
    if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,node_id); if n==nil || n.kind!=.Read { return "Select a Read node" }
    if enabled { if err:=read_address_error(g,n); err!="" { return err } }
    n.callee_id=read_binding(g,n); n.read_address=enabled; sync_read_output(g,n)
    return ""
}
