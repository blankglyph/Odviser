package main

import e "../engine"

// Take the generated positions before applying saved overrides. Authored
// nodes carry their first placement through Save, Undo, and Redo.
remember_node_positions :: proc(g:^e.Graph) {
    for &node in g.nodes {
        if node.layout_origin==nil { node.layout_origin=node.position }
    }
}

restore_projected_layout :: proc(a:^Editor) -> bool {
    started:=profile_navigation_work_start(a)
    defer profile_navigation_work_end(a,.Saved_Layout,started)
    a.relationship_files={}
    a.restored_layout={}
    a.package_cards=nil; a.package_columns=nil
    a.pinned_imports={} // Node IDs and file indices belong to this projection.
    if relation_view(a) && package_relationship_view(a) && a.catalog!=nil {
        prepare_package_cards(a)
        return restore_package_layout(a)
    }
    remember_node_positions(&a.view)
    if relation_view(a) && a.group_by_file && !package_relationship_view(a) { apply_file_frame_positions(a) }
    return e.apply_layout(&a.project,projected_layout_key(a),&a.view)
}

reset_node_layout :: proc(a:^Editor) {
    g:=current_graph(a)
    if g==nil || len(g.nodes)==0 { return }
    if a.viewing { store_view(a) }
    checkpoint(a)
    a.restored_layout={} // Reset deliberately replaces the arrangement.
    a.moving=false; a.grab=false
    clear(&a.move_positions)
    canvas_cache_prepare(a,g); defer canvas_cache_invalidate(a)
    for &node,i in g.nodes {
        if !canvas_scope_visible(a,g,node.scope) { continue }
        if relation_view(a) && a.relationship_files.active { node.position=a.relationship_files.positions[i] }
        else if origin,ok:=node.layout_origin.(e.Vec2); ok { node.position=origin }
    }
    if relation_view(a) { frame_relationship_view(a,a.relation_focus) }
    else if type_root_view(a) || import_root_view(a) { frame_graph(a,false); g.zoom=min(g.zoom,1) }
    else if a.viewing { frame_procedure_flow(a) }
    else { frame_graph(a,false) }
    if a.viewing { store_view(a) }
    a.status="Restored node positions and reframed this view."
}
