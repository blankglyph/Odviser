package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"

// Modes, tabs and Back share the project's nodes. Bookmarks own only the
// navigation context and never borrow storage from the replaceable view arena.
capture_navigation :: proc(a:^Editor,g:^e.Graph,tab_bookmark:=false,entered_scope:e.Id=0) -> Nav_Location {
    allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    previous:=Nav_Location{
        graph=a.active_graph,scope=current_scope(a,g),selected=a.selected,entered_scope=entered_scope,
        view_key=a.view_key,
        body_entry_key=a.body_entry_key,
        entry_key=a.entry_key,
        relation_focus=a.relation_focus,
        catalog_selected_index=a.catalog_selected_index,
        body_source=a.body_source,
        visual_code_root_key=a.visual_code_root_key,
        visual_code_root_source=a.visual_code_root_source,
        relation_kind=a.relation_kind,
        pan=g.pan,zoom=g.zoom,
    }
    // An inactive tab owns these editor keys. Caller history outlives its view.
    if !tab_bookmark {
        previous.view_key=strings.clone(a.view_key,allocator)
        previous.body_entry_key=strings.clone(a.body_entry_key,allocator)
        previous.entry_key=strings.clone(a.entry_key,allocator)
        previous.relation_focus=strings.clone(a.relation_focus,allocator)
        previous.visual_code_root_key=strings.clone(a.visual_code_root_key,allocator)
        previous.body_source.file=strings.clone(a.body_source.file,allocator)
        previous.visual_code_root_source.file=strings.clone(a.visual_code_root_source.file,allocator)
    } else { allocator=runtime.heap_allocator() }
    if a.viewing {
        if import_root_view(a) { previous.kind=.ImportRoot }
        else if type_root_view(a) { previous.kind=.TypeRoot }
        else if procedure_root_view(a) { previous.kind=.ProcedureRoot }
        else if strings.has_prefix(a.view_key,"body:") { previous.kind=.Body }
        else if call_path_active(a) {
            previous.kind=.CallPath; previous.call_query=a.call_query
            if site,_:=selected_call_site(a); site!=nil {
                previous.call_site=site.source
                previous.call_site.file=strings.clone(site.source.file,mem.dynamic_arena_allocator(&a.session_arena))
            }
        }
        else if a.relation_overview { previous.kind=.Overview }
        else { previous.kind=.Relations }
    }
    previous.selection=make([dynamic]e.Id,allocator=allocator)
    for id,selected in a.selection { if selected { append(&previous.selection,id) } }
    return previous
}

remember_recursive_nodes :: proc(a:^Editor,caller:^Nav_Location) {
    caller.recursive_nodes=make([]e.Node_Layout,len(a.view.nodes),mem.dynamic_arena_allocator(&a.session_arena))
    for node,j in a.view.nodes { caller.recursive_nodes[j]={node.id,node.position,node.collapsed,node.stores_expanded} }
}

enter_source_procedure :: proc(a:^Editor,g:^e.Graph,entry:^e.Catalog_Entry) {
    if a.view_mode!=.VisualCode { a.status="Switch to Visual Code to enter a procedure."; return }
    if wait_for_catalog_syntax(a,entry,enter=true) { return }
    if entry==nil { a.status="This call could not be resolved to an indexed procedure."; return }
    if id:=explorer_authored_graph(a,entry); id!=0 {
        append(&a.navigation,capture_navigation(a,g))
        open_graph(a,id,true)
        set_catalog_selected_entry(a,entry)
        return
    }
    if entry.body==nil { if entry.source.file!="" { open_source(a,entry.source) }; a.status="This declaration has no indexed body; its source is shown below."; return }
    previous:=capture_navigation(a,g)
    // A second descent from an already restored caller starts in its private view.
    if previous.kind==.Body && len(a.restored_layout.nodes)>0 { remember_recursive_nodes(a,&previous) }
    append(&a.navigation,previous)
    open_body(a,entry,true)
    // Only a repeated body on the same call stack needs a private arrangement.
    // The newly opened projection already has the latest shared layout, even
    // for indirect recursion (A -> B -> A). Never capture scope bookmarks.
    for i:=len(a.navigation)-1; i>=0; i-=1 {
        caller:=&a.navigation[i]
        if caller.kind!=.Body || caller.entered_scope!=0 || caller.view_key!=a.view_key { continue }
        if len(caller.recursive_nodes)==0 { remember_recursive_nodes(a,caller) }
        break
    }
}

// Only an actual Back operation can display a private recursive frame. Its
// initial values are a baseline for edits, never a replacement project layout.
restore_recursive_caller :: proc(a:^Editor,previous:Nav_Location) {
    nodes:=previous.recursive_nodes
    if previous.kind!=.Body || previous.view_key!=a.view_key || len(nodes)==0 || len(nodes)!=len(a.view.nodes) { return }
    for saved,i in nodes { if saved.id!=a.view.nodes[i].id { return } }
    a.restored_layout.nodes=make(type_of(a.restored_layout.nodes),len(nodes),mem.dynamic_arena_allocator(&a.view_arena))
    for saved,i in nodes {
        node:=&a.view.nodes[i]
        a.restored_layout.nodes[i]={saved,{node.id,node.position,node.collapsed,node.stores_expanded}}
        node.position=saved.position; node.collapsed=saved.collapsed; node.stores_expanded=saved.stores_expanded
    }
}

restore_navigation :: proc(a:^Editor,previous:Nav_Location) -> bool {
    // Bookmarks own the destination and camera. The active workspace owns
    // visibility and the current tab owns grouping, depth and edge filters.
    // Recompute the key and projection together, including on Back.
    switch previous.kind {
    case .Authored:
        a.view_mode=.VisualCode
        if e.graph_by_id(&a.project,previous.graph)==nil { a.status="The caller graph is no longer available."; return false }
        open_graph(a,previous.graph,true)
    case .ProcedureRoot:
        a.view_mode=.VisualCode
        if a.catalog==nil { return false }
        entry:=visual_code_entry_identity(a,previous.visual_code_root_key,previous.visual_code_root_source)
        if entry==nil && previous.visual_code_root_key!="" { a.status="The procedure root is no longer indexed."; return false }
        open_procedure_root(a,entry,true)
    case .TypeRoot:
        a.view_mode=.VisualCode
        entry:=visual_code_entry_identity(a,previous.visual_code_root_key,previous.visual_code_root_source,.Type)
        if !e.ensure_entry_syntax(a.catalog,entry) { return false }
        if entry==nil { a.status="The type is no longer indexed."; return false }
        open_type_root(a,entry,true)
    case .ImportRoot:
        a.view_mode=.VisualCode
        entry:=visual_code_entry_identity(a,previous.visual_code_root_key,previous.visual_code_root_source,.Import)
        if !e.ensure_entry_syntax(a.catalog,entry) { return false }
        if entry==nil { a.status="The import is no longer indexed."; return false }
        open_import_root(a,entry,true)
    case .Body:
        a.view_mode=.VisualCode
        if a.catalog==nil { return false }
        entry:=visual_code_entry_identity(a,previous.body_entry_key,previous.body_source)
        if entry==nil || !e.ensure_entry_syntax(a.catalog,entry) || entry.body==nil { a.status="The caller procedure is no longer indexed."; return false }
        open_body(a,entry,true)
    case .CallPath:
        a.view_mode=.Relationships
        if !restore_call_query(a,previous.call_query) { return false }
        if previous.call_site.file!="" {
            for link,site in a.call_map.sites {
                if a.call_map.relations[site.relation].source==previous.call_site { a.call_site=link; break }
            }
        }
    case .Relations,.Overview:
        a.view_mode=.Relationships
        if a.catalog==nil { a.status="Wait for indexing before returning to the map."; return false }
        if previous.relation_focus!="" && relationship_target(a.catalog,previous.relation_focus)==nil { return false }
        store_view(a)
        a.relation_kind=previous.relation_kind
        a.relation_focus=previous.relation_focus
        a.relation_overview=previous.kind==.Overview
        a.view_key=relationship_view_key(a)
        mem.dynamic_arena_free_all(&a.view_arena)
        old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
        if previous.kind==.Overview {
            a.view=e.overview_projection(a.catalog,previous.relation_focus,relationship_projection_options(a))
            a.view.name="Relationship overview"
        } else {
            a.view=e.relationship_projection(a.catalog,previous.relation_kind,previous.relation_focus,relationship_projection_options(a))
            a.view.name=fmt.aprintf("%v relationships",previous.relation_kind) if a.relationship_filters==nil else "Relationships"
        }
        context.allocator=old
        a.viewing=true
        _=restore_projected_layout(a)
    }
    g:=current_graph(a); if g==nil { return false }
    a.scope=previous.scope
    if e.scope_by_id(g,a.scope)==nil && g.root_scope!=0 { a.scope=g.root_scope }
    a.selected=previous.selected
    clear(&a.selection)
    // Visibility or source edits can reassign a card ID even with the same key.
    remap:=relation_view(a) && previous.view_key!=a.view_key
    if relation_view(a) && previous.selected!=0 && previous.entry_key!="" {
        node:=e.node_by_id(g,previous.selected)
        remap=remap || node==nil || node.callee!=previous.entry_key
    }
    if remap {
        a.selected=0
        if previous.selected!=0 && previous.entry_key!="" {
            for node in g.nodes {
                if node.callee==previous.entry_key { a.selected=node.id; break }
            }
        }
    } else {
        for id in previous.selection { if e.node_by_id(g,id)!=nil { a.selection[id]=true } }
    }
    if a.selected!=0 && e.node_by_id(g,a.selected)!=nil { a.selection[a.selected]=true }
    else { a.selected=0 }
    g.pan=previous.pan; g.zoom=previous.zoom
    if a.viewing { a.restored_layout={private_camera=true,pan=g.pan,zoom=g.zoom} }
    a.entry_key=previous.entry_key
    // A rebuilt projection already owns the current declaration location.
    // Do not replace it with the offset from before a source edit.
    if previous.kind!=.Body {
        a.body_entry_key=previous.body_entry_key; a.body_source=previous.body_source
    }
    if previous.kind!=.ProcedureRoot && previous.kind!=.TypeRoot && previous.kind!=.ImportRoot {
        a.visual_code_root_key=previous.visual_code_root_key; a.visual_code_root_source=previous.visual_code_root_source
    }
    a.catalog_selected_index=previous.catalog_selected_index
    a.source_location={}; a.inspect_id=0; a.source_scroll=0; a.source_tab=0
    a.status="Returned to the caller; its selection and view are restored."
    return true
}
