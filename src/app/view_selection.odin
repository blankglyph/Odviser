package main

import "core:mem"
import "core:strings"
import e "../engine"
import ui "../ui"

// Selection identity is independent of the node IDs used to represent a
// declaration in each projection. Source retains the identity it was opened
// from until the user selects another file or declaration.
View_Selection_Kind :: enum { None, Declaration, Container, Node, Graph }
View_Selection :: struct {
    kind:View_Selection_Kind,
    entry_key:string,
    entry_source:e.Source_Location,
    path,view_key,name:string,
    container_kind:Catalog_Tree_Kind,
    graph,node:e.Id,
    source:e.Source_Location,
}

declaration_view_selection :: proc(entry:^e.Catalog_Entry) -> View_Selection {
    if entry==nil { return {} }
    return {kind=.Declaration,entry_key=entry.key,entry_source=entry.source}
}

own_view_selection :: proc(a:^Editor,selection:View_Selection) -> View_Selection {
    result:=selection; allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    result.entry_key=strings.clone(result.entry_key,allocator)
    result.entry_source.file=strings.clone(result.entry_source.file,allocator)
    result.path=strings.clone(result.path,allocator)
    result.view_key=strings.clone(result.view_key,allocator)
    result.name=strings.clone(result.name,allocator)
    result.source.file=strings.clone(result.source.file,allocator)
    return result
}

projected_view_selection :: proc(a:^Editor) -> View_Selection {
    entry:=selected_catalog_entry(a)
    if a.visual_code_selection_unavailable && a.explorer_selected_path!="" {
        result:=View_Selection{kind=.Container,path=a.explorer_selected_path,container_kind=a.explorer_selected_kind}
        if entry!=nil { result.entry_key=entry.key; result.entry_source=entry.source }
        return result
    }
    if graph:=current_graph(a); graph!=nil {
        if node:=e.node_by_id(graph,a.selected); node!=nil {
            if relation_view(a) || procedure_root_view(a) || type_root_view(a) || import_root_view(a) {
                if a.catalog!=nil && node.callee!="" {
                    if entry==nil || entry.key!=node.callee { entry=e.catalog_entry(a.catalog,node.callee) }
                    if entry!=nil { return declaration_view_selection(entry) }
                }
            } else {
                // Local values belong to the enclosing procedure, regardless
                // of which call was previously inspected in that body.
                if a.viewing { entry=visual_code_entry_identity(a,a.body_entry_key,a.body_source) }
                else { entry=nil }
                if a.catalog!=nil && node.callee!="" {
                    if called:=e.unique_active_catalog_entry(a.catalog,node.callee); called!=nil { entry=called }
                }
                result:=View_Selection{kind=.Node,node=node.id,source=node.source,name=node.name}
                if a.viewing { result.view_key=a.view_key } else { result.graph=graph.id }
                if entry!=nil { result.entry_key=entry.key; result.entry_source=entry.source }
                return result
            }
        }
        if entry==nil && !a.viewing { return {kind=.Graph,graph=graph.id} }
    }
    if entry!=nil { return declaration_view_selection(entry) }
    if a.source_location.file!="" { return {kind=.Container,path=a.source_location.file,container_kind=.File} }
    if !a.visual_code_selection_unavailable && !a.explore_only && e.graph_by_id(&a.project,a.active_graph)!=nil { return {kind=.Graph,graph=a.active_graph} }
    return {}
}

current_view_selection :: proc(a:^Editor) -> View_Selection {
    if a.view_mode==.Source {
        if a.source_view_selection.kind==.None && !a.visual_code_selection_unavailable && !a.explore_only && e.graph_by_id(&a.project,a.active_graph)!=nil { return {kind=.Graph,graph=a.active_graph} }
        return a.source_view_selection
    }
    selection:=projected_view_selection(a)
    if selection==a.view_selection_projection { return a.view_selection }
    return selection
}

retain_view_selection :: proc(a:^Editor,selection:View_Selection) {
    a.view_selection=own_view_selection(a,selection)
    a.view_selection_projection=own_view_selection(a,projected_view_selection(a))
}

forget_view_selection :: proc(a:^Editor) {
    a.view_selection={}; a.view_selection_projection={}
}

view_selection_source :: proc(a:^Editor,selection:View_Selection) -> Source_Content {
    if a.source_location.file!="" { return selected_source_content(a) }
    if selection.kind==.Node && selection.source.file!="" {
        node:=e.Node{source=selection.source,name=selection.name}
        return source_content_for_node(a,&node)
    }
    if selection.kind==.Container && selection.container_kind==.File { return source_content_for_file(selection.path,a.persistence.owner) }
    if selection.kind==.Declaration { return source_content_for_entry(view_selection_entry(a,selection),a.persistence.owner) }
    return selected_source_content(a)
}

view_selection_entry :: proc(a:^Editor,selection:View_Selection) -> ^e.Catalog_Entry {
    if a.catalog==nil { return nil }
    if selection.entry_key!="" {
        for &entry in a.catalog.entries {
            if entry.key==selection.entry_key && entry.source.file==selection.entry_source.file && entry.source.offset==selection.entry_source.offset { return &entry }
        }
        return nil
    }
    if selection.graph!=0 {
        graph:=e.graph_by_id(&a.project,selection.graph); if graph==nil { return nil }
        for &entry in a.catalog.entries {
            if entry.kind==.Procedure && entry.name==graph.name && entry.package_path==e.canonical_path(e.join_path(a.root,graph.package_dir)) { return &entry }
        }
    }
    return nil
}

mode_view_matches_selection :: proc(a:^Editor,state:^Mode_View,selection:View_Selection,mode:View_Mode) -> bool {
    if !state.valid { return false }
    if state.selection!=selection {
        // After reindexing, a dormant map may still have the old offset.
        // Only follow a moved declaration when the key identifies one row.
        if mode!=.Relationships || selection.kind!=.Declaration || state.selection.kind!=.Declaration ||
           selection.entry_key!=state.selection.entry_key { return false }
        target:=relationship_target(a.catalog,selection.entry_key)
        if target==nil || target.source!=selection.entry_source { return false }
    }
    if mode==.Relationships {
        if state.location.kind==.CallPath { return true }
        // A card can be selected on a project map or in another declaration's neighborhood.
        if entry:=view_selection_entry(a,selection); entry!=nil { return state.location.relation_focus==entry.key }
    }
    if mode!=.VisualCode { return true }
    switch selection.kind {
    case .Node:
        if selection.graph!=0 { return state.location.kind==.Authored && state.location.graph==selection.graph }
        return state.location.kind==.Body && state.location.view_key==selection.view_key
    case .Graph: return state.location.kind==.Authored && state.location.graph==selection.graph
    case .Declaration:
        entry:=view_selection_entry(a,selection)
        if entry==nil { return false }
        if id:=explorer_authored_graph(a,entry); id!=0 { return state.location.kind==.Authored && state.location.graph==id }
        return visual_code_mode_matches_entry(state,entry)
    case .None,.Container: return false
    }
    return false
}

select_relationship_focus :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    set_catalog_selected_entry(a,entry)
    a.selected=0; clear(&a.selection); a.inspect_id=0
    if entry==nil { return }
    if graph:=current_graph(a); graph!=nil {
        for &node in graph.nodes {
            if node.callee==entry.key && node.source.file==entry.source.file && node.source.offset==entry.source.offset {
                a.selected=node.id; a.selection[node.id]=true; return
            }
        }
    }
}

remember_source_view :: proc(a:^Editor) {
    state:=&a.mode_views[int(View_Mode.Source)]
    state.valid=true; state.selection=own_view_selection(a,a.source_view_selection)
    state.source_identity=source_identity(a,a.source_view_content)
    state.source_scroll=ui.get_container(&a.ui,"Source view").scroll
}
