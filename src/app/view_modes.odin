package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import ui "../ui"

procedure_root_view :: proc(a:^Editor) -> bool {
    return a.view_mode==.VisualCode && a.viewing && strings.has_prefix(a.view_key,"procedure-root:")
}

visual_code_declaration_available :: proc(entry:^e.Catalog_Entry) -> bool { return entry!=nil && (entry.kind==.Procedure || entry.kind==.Type || entry.kind==.Import) }

source_container_view :: proc(a:^Editor) -> bool {
    return a.view_mode==.Source && (a.source_view_content.whole_file || a.source_view_selection.kind==.Container)
}

relationships_view_available :: proc(a:^Editor) -> bool { return !source_container_view(a) }

visual_code_entry_identity :: proc(a:^Editor,key:string,source:e.Source_Location,kind:e.Catalog_Kind=.Procedure) -> ^e.Catalog_Entry {
    if a.catalog==nil || key=="" { return nil }
    if source.file!="" {
        for &entry in a.catalog.entries { if entry.key==key && entry.source.file==source.file && entry.source.offset==source.offset && entry.kind==kind { return &entry } }
    }
    entry:=e.unique_active_catalog_entry(a.catalog,key)
    if entry!=nil && entry.kind==kind { return entry }
    return nil
}

default_visual_code_entry :: proc(a:^Editor) -> ^e.Catalog_Entry {
    if a.catalog==nil { return nil }
    context.allocator=context.temp_allocator
    selected:^e.Catalog_Entry; best:=100
    configured:=e.canonical_path(e.resolve_path(a.root,a.project.config.entry_package))
    source_package:=e.canonical_path(e.join_path(a.root,"src"))
    for &entry in a.catalog.entries {
        if entry.kind!=.Procedure || !entry.project_source || !entry.active || entry.conditional || entry.test_file { continue }
        rank:=20
        if entry.name=="main" { rank=10; if entry.package_path==source_package { rank=2 }; if entry.package_path==configured { rank=1 } }
        if rank<best { selected=&entry; best=rank }
    }
    if selected==nil { for &entry in a.catalog.entries {
        if entry.kind==.Type && entry.project_source && entry.active && !entry.conditional && !entry.test_file { return &entry }
    } }
    if selected==nil { for &entry in a.catalog.entries {
        if entry.kind==.Import && entry.project_source && entry.active && !entry.test_file { return &entry }
    } }
    return selected
}

open_procedure_root :: proc(a:^Editor,entry:^e.Catalog_Entry=nil,keep_navigation:=false) {
    if a.view_mode!=.VisualCode { a.status="Switch to Visual Code to inspect a procedure."; return }
    if a.catalog==nil { a.status="Wait for source indexing before opening Visual Code."; return }
    // Procedure signatures are complete in the first published catalog.
    a.syntax_retry=false
    entry:=entry
    if entry==nil { entry=visual_code_entry_identity(a,a.visual_code_root_key,a.visual_code_root_source) }
    if entry==nil { entry=visual_code_entry_identity(a,a.visual_code_root_key,a.visual_code_root_source,.Type) }
    if entry==nil { entry=visual_code_entry_identity(a,a.visual_code_root_key,a.visual_code_root_source,.Import) }
    if entry==nil { entry=default_visual_code_entry(a) }
    if entry!=nil && entry.kind==.Type { open_type_root(a,entry,keep_navigation); return }
    if entry!=nil && entry.kind==.Import { open_import_root(a,entry,keep_navigation); return }
    if entry==nil {
        store_view(a)
        a.view_mode=.Relationships; a.visual_code_selection_unavailable=true
        clear_mode_interaction(a); set_catalog_selected_entry(a,nil)
        open_relations(a,.Import,keep_filters=true)
        return
    }
    if entry!=nil && entry.kind!=.Procedure { a.status="Choose a procedure in the explorer."; return }
    a.visual_code_selection_unavailable=false
    forget_view_selection(a)
    store_view(a)
    if !keep_navigation { clear(&a.navigation) }
    a.body_entry_key=""; a.body_source={}; a.relation_focus=""; a.relation_overview=false
    if entry!=nil {
        // Refresh often selects the same procedure. The catalog is new, but
        // the previous session-owned bookmarks are still valid.
        owner:=context.allocator
        context.allocator=context.temp_allocator
        a.visual_code_root_key=retain_bookmark(a.visual_code_root_key,entry.key,owner)
        file:=retain_bookmark(a.visual_code_root_source.file,entry.source.file,owner)
        a.visual_code_root_source=entry.source; a.visual_code_root_source.file=file
        relative:=e.projection_file_identity(a.root,entry.source.file)
        a.view_key=retain_bookmark(a.view_key,fmt.tprintf("procedure-root:v1:%s::%s:%d",relative,entry.name,entry.source.offset),owner)
    } else {
        a.visual_code_root_key=""; a.visual_code_root_source={}
        a.view_key="procedure-root:v1:empty"
    }
    a.catalog_selected_index=catalog_entry_index(a,entry)
    a.entry_key=a.visual_code_root_key
    mem.dynamic_arena_free_all(&a.view_arena)
    old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.view=e.procedure_root_projection(entry)
    if entry==nil { a.view.name="Choose a procedure" }
    context.allocator=old
    a.viewing=true; a.scope=a.view.root_scope; a.selected=0; a.inspect_id=0
    clear(&a.selection); a.source_location={}; source_preview(a)
    if len(a.view.nodes)>0 { a.selected=a.view.nodes[0].id; a.selection[a.selected]=true }
    if !restore_projected_layout(a) { frame_procedure_flow(a) }
    a.status="Double-click the procedure to open its implementation."
}

focus_visual_code_declaration :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if entry==nil { return }
    if entry.kind==.Import { open_import_root(a,entry); return }
    if entry.kind==.Type { open_type_root(a,entry); return }
    if entry.kind==.Procedure { open_visual_code_declaration(a,entry); return }
    focus_declaration(a,entry)
}

// The choice is remembered separately from the currently applicable view.
// Selecting a source container explicitly blocks Visual Code, including a
// file containing procedures. Selecting ordinary nodes inside a procedure does
// not change that procedure context.
visual_code_view_available :: proc(a:^Editor) -> bool {
    if a.visual_code_selection_unavailable || source_container_view(a) { return false }
    if a.view_mode!=.VisualCode {
        selection:=current_view_selection(a)
        if selection.kind==.Node {
            state:=&a.mode_views[int(View_Mode.VisualCode)]
            return mode_view_matches_selection(a,state,selection,.VisualCode)
        }
    }
    if a.view_mode==.VisualCode {
        if !a.viewing { return e.graph_by_id(&a.project,a.active_graph)!=nil }
        if strings.has_prefix(a.view_key,"body:") { return a.body_entry_key!="" }
        if procedure_root_view(a) || type_root_view(a) || import_root_view(a) { return a.visual_code_root_key!="" }
    }
    if entry:=selected_catalog_entry(a); entry!=nil { return visual_code_declaration_available(entry) }
    if !a.explore_only && e.graph_by_id(&a.project,a.active_graph)!=nil { return true }
    state:=&a.mode_views[int(View_Mode.VisualCode)]
    if !state.valid { return false }
    switch state.location.kind {
    case .Authored: return e.graph_by_id(&a.project,state.location.graph)!=nil
    case .ProcedureRoot,.TypeRoot,.ImportRoot: return state.location.visual_code_root_key!=""
    case .Body: return state.location.body_entry_key!=""
    case .Relations,.Overview,.CallPath: return false
    }
    return false
}

selection_view_mode :: proc(a:^Editor,entry:^e.Catalog_Entry) -> View_Mode {
    if a.preferred_view_mode==.Source { return .Source }
    if !visual_code_declaration_available(entry) { return .Relationships }
    return a.preferred_view_mode
}

clear_mode_interaction :: proc(a:^Editor) {
    clear(&a.navigation)
    a.pending_click_node=0; a.click_node=0
    a.wire_node=0; a.wire_socket=0; a.wire_output=false
    a.pending_node=0; a.pending_socket=0; a.pending_output=false
    a.drag_catalog=false; a.moving=false; a.grab=false; a.popup=.None
    a.box_select=false; a.box_armed=false; a.cutting=false; a.lazy=false
}

visual_code_mode_matches_entry :: proc(state:^Mode_View,entry:^e.Catalog_Entry) -> bool {
    if !state.valid { return false }
    if entry==nil { return state.location.kind==.Authored }
    location:=&state.location
    switch location.kind {
    case .ProcedureRoot,.TypeRoot,.ImportRoot:
        return location.visual_code_root_key==entry.key && location.visual_code_root_source.file==entry.source.file && location.visual_code_root_source.offset==entry.source.offset
    case .Body:
        return location.body_entry_key==entry.key && location.body_source.file==entry.source.file && location.body_source.offset==entry.source.offset
    case .Authored,.Relations,.Overview,.CallPath: return false
    }
    return false
}

begin_catalog_selection :: proc(a:^Editor,mode:View_Mode,entry:^e.Catalog_Entry,clear_nodes:bool) -> bool {
    supersede_refresh(a)
    changed:=mode!=a.view_mode
    if changed { remember_mode_view(a); store_view(a); clear_mode_interaction(a); a.view_mode=mode }
    forget_view_selection(a)
    a.explorer_selected_path=""
    set_catalog_selected_entry(a,entry)
    a.visual_code_selection_unavailable=!visual_code_declaration_available(entry)
    if clear_nodes {
        a.selected=0; clear(&a.selection); a.inspect_id=0; a.source_location={}; source_preview(a)
    }
    return changed
}

// Only explicit source selection uses this path. Internal navigation can set
// catalog identities without applying the preference a second time.
apply_declaration_selection_mode :: proc(a:^Editor,entry:^e.Catalog_Entry,clear_nodes:=true,source_only:=false) -> bool {
    mode:=View_Mode.Source if source_only else selection_view_mode(a,entry)
    changed:=begin_catalog_selection(a,mode,entry,clear_nodes)
    if mode==.Source {
        content:Source_Content
        if entry!=nil { content=source_content_for_entry(entry,a.persistence.owner) }
        a.source_view_selection=own_view_selection(a,declaration_view_selection(entry))
        set_source_view_content(a,content)
        a.status="Source: select a file or declaration in the Explorer."
        return true
    }
    if !changed {
        if mode==.VisualCode {
            // Explicit Explorer selection replaces the current procedure even
            // when the view mode itself has not changed.
            clear_mode_interaction(a)
            open_visual_code_declaration(a,entry)
            return true
        }
        return false
    }
    if mode==.VisualCode {
        state:=&a.mode_views[int(mode)]
        if entry!=nil && entry.kind!=.Procedure && mode_view_matches_selection(a,state,declaration_view_selection(entry),mode) && restore_navigation(a,state.location) {
            clear(&a.navigation); append(&a.navigation,..state.navigation[:])
            a.visual_code_selection_unavailable=false
            return true
        }
        open_visual_code_declaration(a,entry)
    } else {
        if entry==nil { open_relations(a,.Import,keep_filters=true) }
        else if entry.kind==.Package { open_relations(a,.Import,entry.key,keep_filters=true) }
        else { open_overview(a,entry.key) }
        set_catalog_selected_entry(a,entry)
    }
    return true
}

// A line, outline symbol or memory step is a position within a file.
select_source_file_identity :: proc(a:^Editor,path:string) {
    selection:=View_Selection{kind=.Container,container_kind=.File,path=path}
    if a.source_view_selection!=selection { a.source_view_selection=own_view_selection(a,selection) }
    a.explorer_selected_path=a.source_view_selection.path
    a.explorer_selected_kind=.File
    set_catalog_selected_entry(a,nil)
    a.visual_code_selection_unavailable=true
}

select_catalog_container :: proc(a:^Editor,kind:Catalog_Tree_Kind,path:string,entry:^e.Catalog_Entry=nil) {
    a.catalog_click_key=""
    entry:=entry if kind==.Directory else nil
    _=begin_catalog_selection(a,.Source,entry,true)
    selection:=View_Selection{kind=.Container,path=path,container_kind=kind}
    if entry!=nil { selection.entry_key=entry.key; selection.entry_source=entry.source }
    a.source_view_selection=own_view_selection(a,selection)
    a.explorer_selected_path=a.source_view_selection.path; a.explorer_selected_kind=kind
    a.status="Source: select a file or declaration in the Explorer."
    if kind==.File { open_source(a,{file=path,line=1}) }
    else {
        clear_source_text(a)
        set_source_view_content(a,{})
        a.status="Click a folder or file to open it. Ctrl+click opens it in a new tab."
    }
}

select_relationship_declaration :: proc(a:^Editor,entry:^e.Catalog_Entry) -> bool {
    // Canvas selection has already chosen the card. Capture its matching source
    // identity with the outgoing Relationships view before switching arenas.
    forget_view_selection(a); a.explorer_selected_path=""; set_catalog_selected_entry(a,entry)
    a.visual_code_selection_unavailable=!visual_code_declaration_available(entry)
    return apply_declaration_selection_mode(a,entry,false)
}

remember_mode_view :: proc(a:^Editor) {
    if a.view_mode==.Source { remember_source_view(a); return }
    g:=current_graph(a); if g==nil { return }
    state:=&a.mode_views[int(a.view_mode)]
    state.location=capture_navigation(a,g); state.valid=true
    state.selection=own_view_selection(a,current_view_selection(a))
    state.visual_code_selection_unavailable=a.visual_code_selection_unavailable
    allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    state.navigation=make([dynamic]Nav_Location,allocator=allocator)
    append(&state.navigation,..a.navigation[:])
}

switch_view_mode :: proc(a:^Editor,mode:View_Mode) {
    if mode==.Relationships && !relationships_view_available(a) { return }
    if mode==.VisualCode && !visual_code_view_available(a) { return }
    a.catalog_click_key=""
    // An already selected Relationships radio is still an explicit choice,
    // especially when Relationships is temporarily replacing Visual Code.
    a.preferred_view_mode=mode
    if mode==a.view_mode {
        if mode==.Relationships {
            if entry:=selected_catalog_entry(a); entry!=nil && entry.key!=a.relation_focus { open_declaration_relationships(a,entry) }
        }
        return
    }
    if refresh_switch_mode(a,mode) { return }
    supersede_refresh(a)
    selection:=own_view_selection(a,current_view_selection(a))
    entry:=view_selection_entry(a,selection)
    if mode==.Source {
        content:=view_selection_source(a,selection)
        remember_mode_view(a); store_view(a)
        set_source_view_content(a,content)
        if content.whole_file {
            select_source_file_identity(a,content.file)
            selection=a.source_view_selection
        } else {
            a.source_view_selection=selection
            set_catalog_selected_entry(a,entry)
        }
        state:=&a.mode_views[int(View_Mode.Source)]
        if mode_view_matches_selection(a,state,selection,mode) && source_identity_matches(state.source_identity,content) {
            ui.get_container(&a.ui,"Source view").scroll=state.source_scroll
            a.source_view_reset_scroll=false
        }
        a.view_mode=.Source; clear_mode_interaction(a)
        a.status="Source: select a file or declaration in the Explorer."
        if !content.available && (selection.kind==.Container && selection.container_kind==.File || selection.kind==.Node && selection.source.file!="") {
            a.status="Source unavailable. Check the file path and refresh the project."
        }
        return
    }
    remember_mode_view(a); store_view(a)
    a.view_mode=mode; clear_mode_interaction(a)
    state:=&a.mode_views[int(mode)]
    if mode_view_matches_selection(a,state,selection,mode) && restore_navigation(a,state.location) {
        clear(&a.navigation); append(&a.navigation,..state.navigation[:])
        a.visual_code_selection_unavailable=state.visual_code_selection_unavailable
        set_catalog_selected_entry(a,entry)
        retain_view_selection(a,selection)
        if mode==.Relationships && selection.kind==.Container && selection.container_kind==.File { open_source(a,{file=selection.path,line=1}) }
        return
    }
    set_catalog_selected_entry(a,entry)
    if mode==.Relationships {
        if a.catalog==nil { a.initial_navigation=true; a.viewing=false; a.status="Indexing source for Relationships..."; return }
        if entry!=nil { open_declaration_relationships(a,entry) } else { open_relations(a,.Import,keep_filters=true) }
        a.visual_code_selection_unavailable=selection.kind==.Container || (selection.kind==.Declaration && entry!=nil && !visual_code_declaration_available(entry))
        if selection.kind==.Container && selection.container_kind==.File {
            open_source(a,{file=selection.path,line=1})
        }
    } else if selection.graph!=0 && !a.explore_only && e.graph_by_id(&a.project,selection.graph)!=nil {
        open_graph(a,selection.graph)
    } else {
        open_visual_code_declaration(a,entry)
    }
    retain_view_selection(a,selection)
}
