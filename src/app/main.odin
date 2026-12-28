package main


import "base:runtime"

import "core:fmt"
import "core:os"
import "core:mem"
import "core:strings"
import "core:strconv"
import "core:thread"
import "core:sync"
import "core:time"
import "core:encoding/json"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Text_Buffer :: struct { bytes:[2048]u8, length:int }
Popup :: enum { None, Add, Helpers, NewGraph, Types, Settings, Choose, ProjectFolder, MissingProject, Variables, OperatorOperation, OperatorType, ExplorerMenu, ExplorerCreate, EditorTabMenu, MemoryFilterChoice, MainMenu, KeyboardHelp, PathTarget, NodeMenu, MemoryScope, DocumentationMenu }
Node_Input_Edit :: struct { graph,node,socket:e.Id, text:Text_Buffer, checkpointed:bool, error:string }
Node_Name_Edit :: struct { graph,node:e.Id, checkpointed:bool }
Connection :: struct { a,ao,b,bi:e.Id }
View_Mode :: enum { VisualCode, Relationships, Source }
Nav_View_Kind :: enum { Authored, ProcedureRoot, Body, Relations, Overview, TypeRoot, ImportRoot, CallPath }
Nav_Location :: struct {
    graph,scope,selected:e.Id,
    entered_scope:e.Id,
    kind:Nav_View_Kind,
    call_query:Call_Query,
    call_site:e.Source_Location,
    view_key,body_entry_key,entry_key,relation_focus:string,
    catalog_selected_index:int,
    body_source:e.Source_Location,
    visual_code_root_key:string,
    visual_code_root_source:e.Source_Location,
    relation_kind:e.Relation_Kind,
    pan:e.Vec2,
    zoom:f32,
    selection:[dynamic]e.Id,
    recursive_nodes:[]e.Node_Layout,
}
Mode_View :: struct {
    valid:bool,
    selection:View_Selection,
    visual_code_selection_unavailable:bool,
    location:Nav_Location,
    navigation:[dynamic]Nav_Location,
    // Identifies the remembered document without borrowing its text, which
    // may be freed while this mode is inactive.
    source_identity:Source_Identity,
    source_scroll:ui.Vec2,
}
Editor :: struct {
    using workspace:Editor_Workspace,
    project:e.Project,
    // Session paths, keys and labels expire when switching projects.
    session_arena,view_arena,generated_arena:mem.Dynamic_Arena,
    // One arena per project generation; see install_project_data.
    document_arena:^mem.Dynamic_Arena,
    document_edits:int,
    document_compact_due:bool,
    root,status:string,
    status_owned:string, // Heap string behind the latest set_status message.
    local_root,settings_root:string,
    explore_only,exploration_smoke:bool,
    type_view_smoke:bool,
    import_view_smoke:bool,
    explorer_smoke:bool,
    profile:Ui_Profile,
    ui:ui.Context,
    selection:map[e.Id]bool,
    recent_projects:Recent_Projects,
    memory_investigation_view:Memory_Investigation_View,
    memory_preload_disabled:bool,
    smoke_frames:int,
    screenshot:string,
    interaction_smoke,operator_smoke,variable_smoke,string_smoke,read_address_smoke,declaration_smoke,sidebar_smoke,view_preference_smoke,branch_smoke:bool,
    store_folding_smoke,store_sidebar_smoke,parameter_inputs_smoke,literals_smoke:bool,
    smoke_state:Interaction_Smoke,
    source_view_smoke:bool,
}

// Everything here is scoped to one open project. Release owned resources
// before replacing it with the same defaults used at process startup.
Editor_Workspace :: struct {
    using tab_content:Editor_Tab_Content,
    tabs:Editor_Tabs,
    // Parsed files survive catalog refreshes within the same project.
    syntax_store:e.Syntax_Store,
    history:e.History,
    pending_catalog_root:string, // Explicit Save only. Follows replacement indexes in this workspace.
    catalog_export:^Catalog_Export,
    catalog_retries:int,
    persistence:Project_Persistence,
    workspace_to_restore:^Workspace_State,
    include_dependencies,include_tests:bool,
    click_node,pending_click_node:e.Id,
    pinned_imports:Package_Target,
    node_menu:Pointer_Action_Menu,
    node_menu_source:e.Source_Location,
    documentation_menu:Pointer_Action_Menu,
    documentation_link:int, // One-based source token offset, valid only while its links are current.
    documentation_focus,documentation_editing:bool,
    documentation_id:ui.Id,
    documentation_preview:Documentation_Preview,
    markdown_paths:[]string,
    markdown_inventory:^Source_Buffer,
    catalog_click_key:string,
    catalog_browse_key,catalog_browse_directory:string,
    catalog_expanded:Catalog_Tree_Expansion,
    catalog_filter_expanded:Catalog_Tree_Expansion,
    catalog_filter_hash:u64,
    catalog_reset_scroll,catalog_reveal_workspace,catalog_reveal_hovered:bool,
    catalog_revealed_workspace:View_Selection,
    catalog_tree_area:ui.Rect,
    explorer_context_path:string,
    explorer_context_kind:Catalog_Tree_Kind,
    explorer_context_selection:View_Selection,
    explorer_action:e.Source_Item,
    explorer_name,explorer_package,explorer_type,explorer_value,explorer_params,explorer_results:Text_Buffer,
    explorer_error:string,
    explorer_menu_position:e.Vec2,
    explorer_menu_open_frame:ui.Frame_Index,
    explorer_menu_selected,explorer_menu_pressed:int,
    explorer_menu_keyboard:bool,
    explorer_reveal_path:string,
    catalog_tree_cache:Catalog_Tree_Cache,
    canvas_cache:Canvas_Cache,
    scope,selected:e.Id,
    view:e.Graph,
    restored_layout:e.Layout_Baseline,
    call_map:e.Call_Path_Map, // Rebuilt alongside view in the view arena.
    allocator_overlay:Allocator_Overlay,
    path_search:Text_Buffer,
    reset_path_search:bool,
    viewing:bool,
    index_job,process_job:^e.Job,
    state_explorer:State_Explorer,
    index_completion_until:f64,
    index_completion_was_syntax:bool,
    pending_index_edit:Index_Edit_View,
    // Background comparison of source on disk with the catalog, and its result.
    scan_job:^e.Job, scan_for_focus,window_was_focused:bool,
    // Replay a Visual Code request when the cached file syntax arrives.
    syntax_retry,syntax_retry_enter,syntax_retry_keep_navigation:bool, syntax_retry_entry:int,
    cache_result_reported:bool,
    catalog:^e.Catalog,
    files:[dynamic]e.Generated_File,
    diagnostics:[dynamic]e.Diagnostic,
    popup:Popup,
    main_menu:Main_Menu_State,
    pending_recent:Maybe(Startup_Project_Selection),
    query,filter_package,filter_tag:Text_Buffer,
    catalog_filters_open:bool,
    favorite_only,show_inactive:bool,
    hidden_catalog_kinds:Catalog_Kinds,
    left_width,right_width,bottom_height:f32,
    reset_label_width,reset_label_grab:i32,
    reset_timeline_resize_cursor:bool,
    memory_details_share:[Memory_Page]f32, // Memory overview details as a share of its height; 0 is the page default
    canvas:gfx.Rectangle,
    compact_visual_code:bool,
    canvas_middle_drag:bool,
    canvas_middle_pointer:gfx.Vector2,
    graph_workspace:gfx.Rectangle,
    memory_view:Memory_View,
    cleanup_review:Cleanup_Review_View,
    review_draft:Memory_Review_Draft,
    graph_sidebar_open:bool,
    graph_sidebar_width:f32,
    graph_sidebar_layout_mode:View_Mode,
    graph_sidebar_consumed_input:bool,
    moving,box_select,box_armed,grab,cutting,lazy,drag_catalog:bool,
    drag_key:string,
    drag_start,last_mouse,box_start,cut_start:gfx.Vector2,
    wire_node,wire_socket:e.Id,
    wire_output:bool,
    lazy_node:e.Id,
    pending_node,pending_socket:e.Id,
    pending_output:bool,
    add_position:e.Vec2,
    replace_id:e.Id,
    choices:[dynamic]Connection,
    inspect_id:e.Id,
    edit_name,edit_value,edit_type,edit_op:Text_Buffer,
    node_input_edit:Node_Input_Edit,
    node_name_edit:Node_Name_Edit,
    node_string_edit:Node_Name_Edit,
    node_type_edit:Node_Name_Edit,
    node_control_hover:bool,
    operator_node:e.Id,
    operator_type_b:bool,
    operator_query:Text_Buffer,
    params,results,package_dir,package_name:Text_Buffer,
    edit_notes,edit_tags:Text_Buffer,
    edit_annotation_key:string,
    compiler,odin_root,entry_package,working_dir,target,roots,collections,defines,arguments:Text_Buffer,
    type_id:e.Id,
    type_is_enum:bool,
    catalog_scroll:int,
    splitter:Panel_Divider,
    splitter_offset:f32,
    mouse_cursor:gfx.MouseCursor,
    dirty:bool,
    framed:bool,
    view_key:string,
    relationship_files:Relationship_File_Layout,
    package_cards:map[e.Id]Package_Card,
    package_columns:[]f32,
    move_positions:map[e.Id]e.Vec2,
    tab_scroll:int,
    process_reported:bool,
    protected_project:bool,
    source_links:Source_Links,
    source_memory:Source_Memory,
    open_project_at:string,
    folder_path,folder_error:string,
    folder_names:[dynamic]string,
}
text_set :: proc(b:^Text_Buffer,s:string) { b.length=min(len(s),len(b.bytes)-1); copy(b.bytes[:],transmute([]u8)s[:b.length]) }
text_get :: proc(b:^Text_Buffer) -> string { return string(b.bytes[:b.length]) }
own_text :: proc(b:^Text_Buffer) -> string { return strings.clone(text_get(b)) }
current_graph :: proc(a:^Editor) -> ^e.Graph {
    if a.view_mode==.Source { return nil }
    if a.viewing {
        relationships:=strings.has_prefix(a.view_key,"relationships:") || strings.has_prefix(a.view_key,"overview:")
        if relationships!=(a.view_mode==.Relationships) { return nil }
        return &a.view
    }
    if a.view_mode==.Relationships { return nil }
    return e.graph_by_id(&a.project,a.active_graph)
}
current_scope :: proc(a:^Editor,g:^e.Graph) -> e.Id { if a.scope!=0 && e.scope_by_id(g,a.scope)!=nil { return a.scope }; return g.root_scope }
checkpoint :: proc(a:^Editor) {
    if !a.viewing { memory_forget(&a.memory_view) }
    old:=context.allocator; context.allocator=runtime.default_context().allocator; e.checkpoint(&a.history,&a.project); context.allocator=old; a.dirty=true
    // Callers keep pointers into the project across this call, so compaction
    // waits for the start of the next frame.
    count_document_edit(a)
}

count_document_edit :: proc(a:^Editor) {
    a.document_edits+=1; if a.document_edits>=DOCUMENT_COMPACT_EDITS { a.document_compact_due=true }
}

document_allocator :: proc(a:^Editor) -> mem.Allocator {
    if a.document_arena!=nil { return mem.dynamic_arena_allocator(a.document_arena) }
    return context.allocator
}

edit_annotation_text :: proc(a:^Editor,field:^string,input:^Text_Buffer) {
    field^=strings.clone(text_get(input),document_allocator(a))
    a.dirty=true
    count_document_edit(a)
}

// The project document owns one arena per generation. Project switches adopt
// the decoded document. Undo/redo and compaction restore a fresh snapshot, so
// replaced document memory never accumulates. Nothing may keep a pointer into
// a.project across frames: hold ids, and clone strings that must outlive it.
DOCUMENT_COMPACT_EDITS :: #config(ODVISER_COMPACT_EDITS,64) // Stress builds use 1.

release_document_arena :: proc(a:^Editor) {
    if a.document_arena==nil { return }
    destroy_arena(a.document_arena); free(a.document_arena,runtime.default_context().allocator); a.document_arena=nil
}

adopt_document :: proc(a:^Editor,project:e.Project,next:^mem.Dynamic_Arena) {
    own_status(a) // A status message must not borrow the outgoing document.
    memory_forget(&a.memory_view)
    release_document_arena(a)
    a.document_arena=next; a.project=project; a.document_edits=0; a.document_compact_due=false
}

install_project_data :: proc(a:^Editor,data:[]u8,keep_generated:=false) -> bool {
    heap:=runtime.default_context().allocator
    next:=new(mem.Dynamic_Arena,heap); mem.dynamic_arena_init(next,heap,heap)
    allocator:=mem.dynamic_arena_allocator(next)
    project:e.Project
    if !e.restore(data,&project,allocator) { mem.dynamic_arena_destroy(next); free(next,heap); return false }
    if keep_generated {
        // Generated-file hashes describe files on disk, not undoable state.
        records:=make([dynamic]e.Generated_Record,0,len(a.project.generated),allocator)
        for record in a.project.generated { append(&records,e.Generated_Record{strings.clone(record.path,allocator),record.content_hash}) }
        project.generated=records
        // Graph undo must not overwrite documentation edited since the checkpoint.
        project.documentation=make([dynamic]e.Symbol_Documentation,0,len(a.project.documentation),allocator)
        for item in a.project.documentation {
            append(&project.documentation,e.Symbol_Documentation{strings.clone(item.key,allocator),strings.clone(item.text,allocator)})
        }
    }
    adopt_document(a,project,next)
    return true
}

install_project :: proc(a:^Editor,p:e.Project) -> bool {
    p:=p; heap:=runtime.default_context().allocator
    old:=context.allocator; context.allocator=heap; data:=e.snapshot(&p); context.allocator=old
    defer delete(data,heap)
    return install_project_data(a,data)
}

// Run at the start of a frame, when no code holds pointers into the project.
compact_document_if_due :: proc(a:^Editor) {
    if !a.document_compact_due || a.moving || a.grab || a.box_select || a.wire_node!=0 { return }
    _=install_project(a,a.project)
}

editor_history_step :: proc(a:^Editor,redo:bool) -> bool {
    h:=&a.history; heap:=runtime.default_context().allocator
    from,to:=&h.undo,&h.redo; if redo { from,to=&h.redo,&h.undo }
    if len(from)==0 { return false }
    // Both history stacks and their snapshots outlive the session arena.
    // The first undo can allocate the redo stack here.
    context.allocator=heap
    current:=e.snapshot(&a.project)
    data:=pop(from)
    if !install_project_data(a,data,keep_generated=true) { append(from,data); delete(current,heap); return false }
    append(to,current); delete(data,heap); return true
}
clear_editor_history :: proc(a:^Editor) { old:=context.allocator; context.allocator=runtime.default_context().allocator; e.clear_history(&a.history); context.allocator=old }
store_view :: proc(a:^Editor) {
    if a.view_mode==.Source || !a.viewing || a.view_key=="" { return }
    context.allocator=document_allocator(a)
    e.store_layout(&a.project,projected_layout_key(a),&a.view,&a.restored_layout,relationships=relation_view(a))
    // Navigation snapshots are automatic. Actual edits mark the document
    // dirty at the point of change, even before leaving the active view.
    a.persistence.view_snapshot_pending=true
}
save_editor :: proc(a:^Editor,include_workspace:=true) -> string {
    if a.protected_project { return "Cannot replace unreadable project metadata. Restore read access and reopen the project." }
    if !e.project_root_current(a.persistence.owner) {
        a.persistence.document_failed=true
        return e.ROOT_CHANGED
    }
    store_view(a); a.project.workspace={a.left_width,a.right_width,a.bottom_height,a.active_graph}
    err:string
    if a.explore_only {
        err=e.save_exploration_project(a.root,&a.project,&a.persistence.revision,a.persistence.owner)
    }
    else { err=e.save_project(a.root,&a.project,a.persistence.owner) }
    a.persistence.document_failed=err!=""
    if err!="" {
        a.persistence.session_only= !metadata_writable(a.root,a.persistence.owner)
        return err
    }
    a.dirty=false; a.persistence.session_only=false; a.persistence.view_snapshot_pending=false
    if include_workspace { return save_editor_workspace(a) }
    return ""
}
save_editor_on_leave :: proc(a:^Editor) -> string {
    err:string
    if a.dirty || a.persistence.view_snapshot_pending && !a.persistence.session_only {
        failure:=save_editor(a,include_workspace=false)
        if a.dirty { err=failure }
    }
    if err=="" && (a.persistence.workspace_dirty || !a.persistence.session_only && !startup_run_is_automated(a)) {
        failure:=save_editor_workspace(a)
        if a.persistence.workspace_dirty { err=failure }
    }
    // No more UI frames are guaranteed. Finish an explicit export before
    // the outgoing job is stopped, even if the last autosave failed.
    if export_err:=service_pending_catalog_save(a,leaving=true); export_err!="" {
        err=fmt.aprintf("%s\n%s",err,export_err) if err!="" else export_err
    }
    if review_draft_pending(a) {
        warning :: "An unsaved Memory review draft will be lost. Return to Memory → Review and export to finish it, or use Edit → Copy review draft."
        return fmt.aprintf("%s\n%s",err,warning) if err!="" else warning
    }
    return err
}
open_graph :: proc(a:^Editor,id:e.Id,keep_navigation:=false) { store_view(a); forget_view_selection(a); a.explorer_selected_path=""; a.view_mode=.VisualCode; a.visual_code_selection_unavailable=false; if !keep_navigation { clear(&a.navigation) }; a.viewing=false; a.entry_key=""; a.body_entry_key=""; a.catalog_selected_index=-1; a.source_location={}; a.relation_overview=false; a.relation_focus=""; a.active_graph=id; g:=current_graph(a); if g!=nil { a.scope=g.root_scope }; a.selected=0; clear(&a.selection); a.inspect_id=0 }
Source_Open_Destination :: enum { Preview, New_Tab }
open_source :: proc(a:^Editor,location:e.Source_Location,destination:=Source_Open_Destination.Preview,expected:string="") {
    new_tab:=destination==.New_Tab
    if !new_tab && a.catalog==nil { supersede_refresh(a) }
    started:=profile_navigation_work_start(a)
    defer profile_navigation_work_end(a,.Source_Open,started)
    buffer:=source_buffer_new()
    data,err:=read_navigation_source(location.file,source_buffer_allocator(buffer),a.persistence.owner)
    if err=="" && expected!="" && string(data)!=expected {
        err="Source changed. Refresh Memory to navigate to this allocation."
    }
    if err!="" {
        source_buffer_release(&buffer)
        if !new_tab {
            a.source_location={}; clear_source_text(a)
            if a.view_mode==.Source { set_source_view_content(a,{}) }
        }
        a.status=err; return
    }
    install_source_file(a,location,buffer,data,new_tab)
}

install_source_file :: proc(a:^Editor,location:e.Source_Location,buffer:^Source_Buffer,data:[]u8,new_tab:bool) {
    location:=location
    // Restored native paths must match the C outline's exact location keys.
    // Own the path across catalog replacements.
    if src:=e.c_source(a.catalog,location.file); src!=nil { location.file=src.path }
    location.file=strings.clone(location.file)
    if new_tab { new_editor_tab(a) }
    source_buffer_release(&a.source_text_buffer); a.source_text_buffer=buffer
    a.source_text=string(data); a.source_location=location; source_preview(a,max(0,location.line-1))
    if a.view_mode!=.Source { return }
    select_source_file_identity(a,location.file)
    set_source_view_content(a,source_content_for_location(location.file,a.source_text,location,true))
    a.source_view_start_line=max(0,location.line-1)
    if new_tab {
        // A recorded token offset applies only while the indexed bytes still match the file.
        exact:=false
        if location.column>0 && a.catalog!=nil {
            for file in a.catalog.files {
                if file!=nil && same_path(file.fullpath,location.file) {
                    exact=file.src==a.source_text
                    break
                }
            }
        }
        source_reveal_location(a,location,exact)
        a.source_outline.selected=0
        if exact {
            for s,i in a.source_outline.symbols {
                if s.source!=location { continue }
                if a.source_outline.selected!=0 { a.source_outline.selected=0; break }
                a.source_outline.selected=i+1
            }
        }
        set_status(a,"Showing %s:%d",a.source_view_content.title,a.source_view_target_line)
    }
}
select_diagnostic :: proc(a:^Editor,d:e.Diagnostic) {
    if d.graph!=0 { open_graph(a,d.graph); a.selected=d.node; if d.node!=0 { a.selection[d.node]=true; frame_graph(a,true) } }
    else if d.source.file!="" { open_source(a,d.source) }; a.status=d.message
}
go_parent :: proc(a:^Editor) {
    g:=current_graph(a); if g==nil { return }; scope:=e.scope_by_id(g,current_scope(a,g))
    if a.view_mode==.Relationships {
        if call_path_active(a) { return_from_call_path(a) }
        else if package_relationship_view(a) && a.relation_focus!="" {
            open_project_relationships(a,false,{},nil)
        }
        else { open_relations(a,.Import) }
        return
    }
    if scope!=nil && scope.parent!=0 {
        if len(a.navigation)>0 {
            previous:=a.navigation[len(a.navigation)-1]
            same_graph:=previous.kind==.Authored && !a.viewing && previous.graph==a.active_graph
            same_body:=previous.kind==.Body && a.viewing && previous.body_entry_key==a.body_entry_key
            if (previous.scope==scope.parent || previous.entered_scope==scope.id) && (same_graph || same_body) {
                _=pop(&a.navigation); restore_parent_scope(a,g,previous); return
            }
        }
        a.scope=scope.parent; a.selected=0; clear(&a.selection); frame_procedure_flow(a)
    }
    else if len(a.navigation)>0 {
        previous:=pop(&a.navigation)
        if restore_navigation(a,previous) { restore_recursive_caller(a,previous) }
    }
    else if a.viewing {
        if entry:=visual_code_entry_identity(a,a.body_entry_key,a.body_source); entry!=nil {
            open_procedure_root(a,entry)
        } else if a.explore_only {
            open_procedure_root(a)
        } else { open_graph(a,a.active_graph) }
    }
}
open_body :: proc(a:^Editor,entry:^e.Catalog_Entry,keep_navigation:=false) {
    if a.view_mode!=.VisualCode { a.status="Switch to Visual Code to enter a procedure."; return }
    if wait_for_catalog_syntax(a,entry,keep_navigation) { return }
    if entry==nil || entry.body==nil { a.status="This procedure has no indexed body to enter."; return }
    memory_forget(&a.memory_view)
    a.visual_code_selection_unavailable=false
    forget_view_selection(a)
    a.source_location={}
    a.relation_overview=false; a.relation_focus=""
    set_catalog_selected_entry(a,entry)
    store_view(a); a.body_entry_key=strings.clone(entry.key); a.body_source=entry.source; a.body_source.file=strings.clone(entry.source.file); if !keep_navigation { clear(&a.navigation) }
    mem.dynamic_arena_free_all(&a.view_arena); old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    started:=profile_navigation_work_start(a)
    a.view=e.body_projection(entry,a.catalog); context.allocator=old
    profile_navigation_work_end(a,.Body_Projection,started)
    // Expanded expressions change sequential node identities. Keep existing
    // arrangements for procedures whose projection still has the old shape.
    version:=13
    for &node in a.view.nodes {
        if e.inline_loop(&node) { version=21; break }
        if node.kind==.Switch || node.kind==.TypeSwitch { version=max(version,20) }
        if node.kind==.When || node.kind==.OrElse || node.kind==.StructType ||
           node.kind==.Field && node.operation=="Index read" && len(node.outputs)>1 ||
           node.kind==.Call && node.operation=="Load at compile time" { version=max(version,19) }
        if node.kind==.DynamicArrayType || node.kind==.ArrayType || node.kind==.SliceType || node.kind==.ProcedureLiteral ||
           node.kind==.Call && (node.operation=="Procedure value" || node.operation=="Allocate collection") { version=max(version,18) }
        if node.kind==.Ternary || node.kind==.TypeAssertion { version=max(version,17) }
        if node.kind==.Context || node.kind==.Break || node.kind==.MapType || node.kind==.LabeledBlock { version=max(version,16) }
        if node.kind==.Defer || node.kind==.Slice || node.kind==.Continue { version=max(version,15) }
        if node.kind==.ConditionalOperand || node.kind==.BinaryOperator || node.kind==.ImplicitSelector { version=max(version,14) }
    }
    relative:=e.projection_file_identity(a.root,entry.source.file)
    a.view_key=fmt.aprintf("body:v%d:%s::%s:%d",version,relative,entry.name,entry.source.offset)
    a.viewing=true; a.scope=a.view.root_scope; a.selected=0; a.inspect_id=0; clear(&a.selection); if !restore_projected_layout(a) { frame_procedure_flow(a) }
    set_status(a,"%s body / Double-click a call to open it. Tab returns to the parent.",entry.name)
    tracking_restore(a)
}
retain_bookmark :: proc(previous,value:string,allocator:=context.allocator) -> string {
    if previous==value { return previous }
    return strings.clone(value,allocator)
}

open_relations :: proc(a:^Editor,kind:e.Relation_Kind,focus:="",keep_filters:=false) {
    if a.view_mode!=.Relationships { a.status="Switch to Relationships to inspect dependencies."; return }
    if a.catalog==nil { return }; store_view(a); a.relation_kind=kind; a.relation_focus=retain_bookmark(a.relation_focus,focus); a.relation_overview=false; a.source_location={}
    if !keep_filters { a.relationship_filters=nil }
    a.view_key=relationship_view_key(a)
    clear(&a.navigation); mem.dynamic_arena_free_all(&a.view_arena); old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.view=e.relationship_projection(a.catalog,kind,focus,relationship_projection_options(a))
    a.view.name=fmt.aprintf("%v relationships",kind) if a.relationship_filters==nil else "Relationships"
    context.allocator=old; a.viewing=true; a.scope=a.view.root_scope; a.selected=0; a.inspect_id=0; clear(&a.selection); if !restore_projected_layout(a) { frame_relationship_view(a,focus) }
    set_status(a,"%v map: %d declarations / %d connections. Fit all shows the complete view; pan and zoom to inspect.",kind,len(a.view.nodes),len(a.view.links))
}
editor_index_config :: proc(a:^Editor) -> (e.Config,string) {
    config:=a.project.config
    scope,err:=read_analysis_scope(a.root,config.exclusions,&a.persistence.scope_unreadable)
    config.exclusions=scope
    return config,err
}

start_editor_index :: proc(a:^Editor,ignore_cache:=false) {
    discard_catalog_export(a)
    if a.index_job!=nil && a.persistence.session_only && !a.protected_project {
        a.persistence.session_only= !metadata_writable(a.root,a.persistence.owner)
    }
    previous:=a.index_job; a.index_job=nil
    defer if a.index_job==nil { e.destroy_job(previous) }
    a.index_completion_until=0
    a.pending_index_edit={}
    a.cache_result_reported=false
    context.allocator=context.temp_allocator
    if a.persistence.owner.handle!={} && !e.project_root_current(a.persistence.owner) { a.status=e.ROOT_CHANGED; return }
    config,err:=editor_index_config(a)
    if err!="" { set_status(a,"%s",err); return }
    cache:=editor_index_cache_path(a)
    a.persistence.index_failed=cache=="" && a.local_root!=""
    a.index_job=e.start_job(.Index,a.root,config,cache_path=cache,ignore_index_cache=ignore_cache,syntax_store=&a.syntax_store,index_c=true,index_asm=true,index_ld=true,collect_markdown=true,read_only_cache=a.persistence.session_only,owner=a.persistence.owner,previous_index=previous)
}
refresh_index :: proc(a:^Editor,ignore_cache:=false) {
    // A published catalog can already have Memory results while its worker
    // is saving. Retire readers before transferring the job to its successor.
    if a.tabs.request.kind==.Definition || a.tabs.request.kind==.Follow { a.tabs.request={} }
    invalidate_tab_catalogs(a,suspend_views=true)
    memory_forget(&a.memory_view)
    if a.viewing { store_view(a); a.viewing=false }
    a.mode_views={}; clear(&a.navigation)
    source_history_clear(&a.source_history)
    invalidate_catalog_tree_cache(&a.catalog_tree_cache)
    set_markdown_paths(a,nil)
    a.catalog=nil; a.entry_key=""; a.catalog_selected_index=-1; a.catalog_click_key=""; a.catalog_reset_scroll=true
    a.source_location={}; clear_source_text(a); set_source_view_content(a,{})
    a.source_links.ready=false; a.source_links.catalog=nil
    stop_source_scan(a); a.syntax_retry=false
    a.status="Indexing source in background..."; start_editor_index(a,ignore_cache)
}
generate_project :: proc(a:^Editor,write:bool) -> bool {
    if a.explore_only { a.status="Read-only exploration: generation and authoring are disabled. Layouts and notes save in the local workspace."; return false }
    if err:=e.validate_plain_path(a.root); err!="" { a.status=err; return false }
    if write && a.protected_project { a.status="Cannot generate over an unreadable project; open a different project directory."; return false }
    mem.dynamic_arena_free_all(&a.generated_arena); previous:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.generated_arena)
    a.files,a.diagnostics=e.generate(&a.project,a.root); context.allocator=previous
    if len(a.diagnostics)>0 { a.status="Graph validation failed; select a diagnostic below"; a.source_tab=1; return false }
    if write { store_view(a); a.project.workspace={a.left_width,a.right_width,a.bottom_height,a.active_graph}; err:=e.write_generated(a.root,&a.project,a.files[:],a.persistence.owner); if err!="" { a.status=err; return false }; a.dirty=false }
    a.status="Generated ordinary Odin and source mappings"; a.source_tab=0; return true
}
start_compiler :: proc(a:^Editor,kind:e.Job_Kind,run:=false) {
    if a.explore_only { a.status="Read-only exploration: check, build, and run are disabled."; return }
    if err:=validate_compiler_workspace(a.root,a.project.config); err!="" { a.status=err; return }
    if a.process_job!=nil && !e.job_done(a.process_job) { a.status="A process is running; use Stop first"; return }
    if !generate_project(a,true) { return }; e.destroy_job(a.process_job)
    maps:[dynamic]e.Source_Map; for f in a.files { append(&maps,..f.mappings[:]) }
    a.process_job=e.start_job(kind,a.root,a.project.config,maps[:],run,owner=a.persistence.owner); a.process_reported=false; a.status="Compiler running..."; a.source_tab=2
}
GIT_IGNORE_WARNING :: "Git ignore rules unavailable. Scanning all other project files."

inspect_project_catalog :: proc(folder:string,with_syntax:=false) -> (catalog:e.Catalog,err:string) {
    if err=validate_project_open(folder); err!="" { return }
    p,load_err:=load_exploration_workspace(folder)
    if load_err!="" { return {},load_err }
    e.set_default_odin_root(&p.config)
    // Inspection is read-only, including when the cache is missing or stale.
    p.config.exclusions,err=read_analysis_scope(folder,p.config.exclusions)
    if err!="" { return }
    if with_syntax { catalog=e.build_catalog(folder,&p.config) }
    else { e.build_catalog_into(&catalog,folder,&p.config,nil,e.index_cache_path(folder),nil,inspect_only=true) }
    // Keep the TSV, JSON and contract report streams machine-readable.
    if catalog.git_ignore!=nil && catalog.git_ignore.unavailable {
        fmt.eprintln("Warning:",GIT_IGNORE_WARNING)
    }
    return
}

cli :: proc(args:[]string) -> bool {
    if len(args)<2 { return false }
    command:=args[1]
    if command=="--markdown-renderer" {
        fmt.println("mermaid" if EXTENDED_MERMAID else "basic")
        return true
    }
    if command=="--help" {
        fmt.println("Odviser [project directory] [--smoke frames] [--screenshot file.png]\n  --explore SOURCE  Browse source in read-only mode\n  --check-readonly DIR  Check read-only parameter contracts\n  --index DIR      Print the source catalog as tab-separated text\n  --index-c DIR [CONFIG.json]  Print local C symbols, bindings and calls as JSON\n  --markdown-renderer  Print the compiled Markdown renderer")
        if !PROJECT_AUTHORING_ENABLED { fmt.println(PROJECT_AUTHORING_DISABLED_REASON) }
        return true
    }
    if !(command=="--demo" || command=="--variable-declarations-demo" || command=="--literals-demo" || command=="--generate" || command=="--check" || command=="--run" || command=="--index" || command=="--check-readonly" || command=="--index-c") { return false }
    if len(args)<3 { fmt.eprintln("Project directory required"); os.exit(2) }
    root:=e.absolute_path(args[2])
    if command=="--check-readonly" {
        if len(args)!=3 { fmt.eprintln("Usage: Odviser --check-readonly DIR"); os.exit(2) }
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        catalog,err:=inspect_project_catalog(root,with_syntax=true)
        if err!="" { fmt.eprintln(err); os.exit(1) }
        index:=e.build_state_index(&catalog)
        report,ok:=e.state_contract_report(&index)
        fmt.print(report)
        if !ok { os.exit(1) }
        return true
    }
    if command=="--index-c" {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        options:e.C_Config
        if len(args)>3 {
            data,err:=os.read_entire_file(args[3],context.allocator)
            if err!=nil || json.unmarshal(data,&options)!=nil { fmt.eprintln("Cannot read C index configuration",args[3]); os.exit(2) }
        }
        catalog,err:=inspect_project_catalog(root,with_syntax=true)
        if err!="" { fmt.eprintln(err); os.exit(1) }
        index:=e.build_c_index(&catalog,options)
        data,encode_err:=json.marshal(index,{use_enum_names=true})
        if encode_err!=nil { fmt.eprintln(encode_err); os.exit(1) }
        fmt.println(string(data))
        if index.incomplete { os.exit(1) }
        return true
    }
    if command=="--index" {
        catalog,err:=inspect_project_catalog(root)
        if err!="" { fmt.eprintln(err); os.exit(1) }
        for entry in catalog.entries { fmt.printf("%v\t%s\t%s\n",entry.kind,entry.package_name,entry.name) }
        fmt.printf("%d declarations, %d files, %d relationships\n",len(catalog.entries),catalog.file_count,len(catalog.relations))
        return true
    }
    if !PROJECT_AUTHORING_ENABLED { fmt.eprintln(PROJECT_AUTHORING_DISABLED_REASON); os.exit(2) }
    if project_requires_exploration(root) { fmt.eprintln("This project is read-only"); os.exit(2) }
    if err:=e.validate_plain_path(root); err!="" { fmt.eprintln(err); os.exit(2) }
    p:=e.new_project()
    if command=="--demo" { err:=e.create_demo_files(root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }; fmt.println("Created example project:",root); return true }
    if command=="--variable-declarations-demo" { err:=e.create_variable_declaration_demo_files(root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }; fmt.println("Created Variable Declarations demo:",root); return true }
    if command=="--literals-demo" { err:=e.create_literals_demo_files(root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }; fmt.println("Created Literals demo:",root); return true }
    loaded,err:=e.load_project(root); if err!="" { fmt.eprintln(err); os.exit(1) }; p=loaded
    if p.exploration_source!="" { fmt.eprintln("Read-only exploration workspace: generation, check, build, and run are disabled"); os.exit(2) }
    e.set_default_odin_root(&p.config)
    if command!="--generate" { if err:=validate_compiler_workspace(root,p.config); err!="" { fmt.eprintln(err); os.exit(2) } }
    files,diagnostics:=e.generate(&p,root)
    if len(diagnostics)>0 { for d in diagnostics { fmt.eprintln(d.message) }; os.exit(1) }
    if write_error:=e.write_generated(root,&p,files[:]); write_error!="" { fmt.eprintln(write_error); os.exit(1) }
    if command=="--generate" { fmt.println("Generated",len(files),"file(s)"); return true }
    maps:[dynamic]e.Source_Map; for file in files { append(&maps,..file.mappings[:]) }; kind:=e.Job_Kind.Check; if command=="--run" { kind=.Build }
    job:=e.start_job(kind,root,p.config,maps[:],command=="--run"); thread.join(job.worker); fmt.print(strings.to_string(job.output)); code:=job.exit_code; e.destroy_job(job)
    if code!=0 { os.exit(1) }; return true
}
main :: proc() {
    if cli(os.args) { return }
    when e.MEMORY_BENCH { e.bench_start() }
    a:=new(Editor); initialize_editor_workspace(a); defer free(a,runtime.default_context().allocator)
    mem.dynamic_arena_init(&a.session_arena); mem.dynamic_arena_init(&a.view_arena); mem.dynamic_arena_init(&a.generated_arena)
    defer mem.dynamic_arena_destroy(&a.session_arena); defer mem.dynamic_arena_destroy(&a.view_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
    defer release_document_arena(a)
    defer delete(a.status_owned,runtime.default_context().allocator)
    a.local_root=odviser_home(); a.settings_root=odviser_settings_directory(); a.root=e.absolute_path("."); a.selection=make(map[e.Id]bool); defer delete(a.selection)
    explicit_project:=false
    for i:=1; i<len(os.args); i+=1 {
        if os.args[i]=="--smoke" && i+1<len(os.args) { v,_:=strconv.parse_int(os.args[i+1]); a.smoke_frames=v; i+=1 }
        else if os.args[i]=="--profile-frames" && i+1<len(os.args) { v,ok:=strconv.parse_int(os.args[i+1]); if !ok || v<=0 { fmt.eprintln("Profile frame count must be positive"); os.exit(2) }; a.profile.count=v; i+=1 }
        else if os.args[i]=="--profile-output" && i+1<len(os.args) { a.profile.output=os.args[i+1]; i+=1 }
        else if os.args[i]=="--profile-memory" { a.profile.memory=true }
        else if os.args[i]=="--profile-memory-navigation" && i+1<len(os.args) { a.profile.memory=true; a.profile.navigation.procedure=os.args[i+1]; i+=1 }
        else if os.args[i]=="--profile-procedure" && i+1<len(os.args) { a.profile.procedure=os.args[i+1]; i+=1 }
        else if os.args[i]=="--interaction-smoke" { a.interaction_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--operator-smoke" { a.operator_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--variable-smoke" { a.variable_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--string-smoke" { a.string_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--read-address-smoke" { a.read_address_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--declaration-smoke" { a.declaration_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--sidebar-smoke" { a.sidebar_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--view-preference-smoke" { a.view_preference_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--source-view-smoke" { a.source_view_smoke=true; a.smoke_frames=650 }
        else if os.args[i]=="--type-view-smoke" { a.type_view_smoke=true; a.smoke_frames=300 }
        else if os.args[i]=="--import-view-smoke" { a.import_view_smoke=true; a.smoke_frames=300 }
        else if os.args[i]=="--branch-smoke" { a.branch_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--store-folding-smoke" { a.store_folding_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--store-sidebar-smoke" { a.store_sidebar_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--parameter-inputs-smoke" { a.parameter_inputs_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--literals-smoke" { a.literals_smoke=true; a.smoke_frames=600 }
        else if os.args[i]=="--explorer-smoke" { a.explorer_smoke=true; a.smoke_frames=1200 }
        else if os.args[i]=="--exploration-smoke" { a.exploration_smoke=true; a.smoke_frames=3600 }
        else if os.args[i]=="--explore" && i+1<len(os.args) { explicit_project=true; a.explore_only=true; a.root=e.absolute_path(os.args[i+1]); i+=1 }
        else if os.args[i]=="--screenshot" && i+1<len(os.args) { a.screenshot=os.args[i+1]; i+=1 }
        else if strings.has_prefix(os.args[i],"--") { fmt.eprintln("Unknown option or missing option value:",os.args[i]); os.exit(2) }
        else { explicit_project=true; a.root=e.absolute_path(os.args[i]) }
    }
    if !PROJECT_AUTHORING_ENABLED && startup_uses_smoke_fixture(a) { fmt.eprintln(PROJECT_AUTHORING_DISABLED_REASON); os.exit(2) }
    if !startup_run_is_automated(a) {
        a.memory_investigation_view=load_memory_investigation_view(a.settings_root)
        a.memory_preload_disabled=load_memory_preload_disabled(a.settings_root)
    }
    if a.profile.navigation.procedure!="" && (a.profile.count==0 || !a.explore_only) {
        fmt.eprintln("--profile-memory-navigation requires --explore SOURCE --profile-frames COUNT")
        os.exit(2)
    }
    // Startup arguments and disposable smoke paths can span several projects.
    startup:mem.Dynamic_Arena; mem.dynamic_arena_init(&startup); defer mem.dynamic_arena_destroy(&startup)
    context.allocator=mem.dynamic_arena_allocator(&startup)
    if a.exploration_smoke && (!explicit_project || !a.explore_only) {
        fmt.eprintln("--exploration-smoke requires --explore with a disposable source project"); os.exit(2)
    }
    if !explicit_project && !startup_uses_smoke_fixture(a) { _=restore_startup_project(a) }
    else if !startup_run_is_automated(a) { cache_recent_projects(a,read_recent_projects(a.settings_root)) }
    if a.explorer_smoke {
        a.root=e.temporary_project_path("explorer-smoke")
        if err:=os.make_directory_all(a.root); err!=nil { fmt.eprintln(err); os.exit(1) }
    }
    if a.interaction_smoke { a.root=e.temporary_project_path("interaction-smoke"); demo:=e.new_project(); err:=e.create_demo_files(a.root,&demo); if err!="" { fmt.eprintln(err); os.exit(1) } }
    if a.operator_smoke {
        a.root=e.temporary_project_path("operator-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.variable_smoke {
        a.root=e.temporary_project_path("variable-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.string_smoke {
        a.root=e.temporary_project_path("string-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.read_address_smoke {
        a.root=e.temporary_project_path("read-address-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.declaration_smoke {
        a.root=e.temporary_project_path("declaration-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.sidebar_smoke {
        a.root=e.temporary_project_path("sidebar-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.view_preference_smoke {
        a.root=e.temporary_project_path("view-preference-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.source_view_smoke {
        a.root=e.temporary_project_path("source-view-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.type_view_smoke {
        a.root=e.temporary_project_path("type-view-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.import_view_smoke {
        a.root=e.temporary_project_path("import-view-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.branch_smoke {
        a.root=e.temporary_project_path("branch-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.store_folding_smoke {
        a.root=e.temporary_project_path("store-folding-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.store_sidebar_smoke {
        a.root=e.temporary_project_path("store-sidebar-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.parameter_inputs_smoke {
        a.root=e.temporary_project_path("parameter-inputs-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.literals_smoke {
        a.root=e.temporary_project_path("literals-smoke")
        p:=e.new_project(); err:=e.save_project(a.root,&p); if err!="" { fmt.eprintln(err); os.exit(1) }
    }
    if a.interaction_smoke && a.explore_only { fmt.eprintln("Use --exploration-smoke to test a read-only source tree"); os.exit(2) }
    // A smoke's disposable project is removed after it passes, once the jobs
    // deferred below have stopped. A failed smoke exits earlier and keeps it.
    smoke_root:=strings.clone(a.root) if startup_uses_smoke_fixture(a) else ""
    defer if smoke_root!="" { _=os.remove_all(smoke_root) }
    context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
    if err:=prepare_editor_project(a); err!="" {
        fmt.eprintln(err)
        if !startup_run_is_automated(a) { gfx.show_startup_error(fmt.tprintf("%s\n\n%s",a.root,err)) }
        os.exit(2)
    }
    if !install_project(a,a.project) { fmt.eprintln("Cannot prepare the project document"); os.exit(2) }
    if err:=remember_startup_project(a); err!="" { fmt.eprintln(err) }
    apply_project_defaults(a)
    window_placement:Maybe(gfx.Window_Placement)
    if !startup_run_is_automated(a) { window_placement=load_window_placement(a.settings_root) }
    if !gfx.open_window(1440,920,"Odviser",a.smoke_frames>0 || a.screenshot!="",window_placement) { os.exit(1) }
    defer gfx.close_window()
    for path in ([]string{"C:/Windows/Fonts/segoeui.ttf","/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf","/usr/share/fonts/TTF/DejaVuSans.ttf","/System/Library/Fonts/Supplemental/Arial.ttf"}) {
        if os.exists(path) { ui_font=gfx.open_font(path); if ui_font!=nil { break } }
    }
    if ui_font==nil { ui_font=gfx.fallback_font() }
    if ui_font==nil { fmt.eprintln("Could not load a UI font"); os.exit(1) }
    heading_font=gfx.styled_font(ui_font,{.BOLD})
    italic_font=gfx.styled_font(ui_font,{.ITALIC})
    bold_italic_font=gfx.styled_font(ui_font,{.BOLD,.ITALIC})
    source_font=ui_font
    for path in ([]string{"C:/Windows/Fonts/consola.ttf","/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf","/usr/share/fonts/TTF/DejaVuSansMono.ttf","/System/Library/Fonts/Menlo.ttc"}) {
        if os.exists(path) { if face:=gfx.open_font(path); face!=nil { source_font=face; break } }
    }
    ui.init(&a.ui,gfx.clipboard_set,gfx.clipboard_get)
    defer ui.destroy(&a.ui)
    a.ui.style.heading_font=ui.Font(HEADING_FONT_TAG)
    a.ui.style.emphasis_font=ui.Font(EMPHASIS_FONT_TAG)
    a.ui.text_width=proc(font:ui.Font,text:string)->i32 { return i32(gfx.measure(ui_font_face(font),text,f32(ui_font_size(font))).x) }; a.ui.text_height=proc(font:ui.Font)->i32 { return ui_font_size(font)+2 }
    refresh_index(a)
    load_editor_workspace(a)
    defer release_editor_workspace(a)
    frames:=0
    for {
        context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
        if !gfx.poll() {
            if allow_editor_leave(a) { break }
            gfx.cancel_close()
            continue
        }
        compact_document_if_due(a)
        if a.interaction_smoke { smoke_input(a,frames) }
        if a.operator_smoke { operator_smoke_input(a,frames) }
        if a.variable_smoke { variable_smoke_input(a,frames) }
        if a.string_smoke { string_smoke_input(a,frames) }
        if a.read_address_smoke { read_address_smoke_input(a,frames) }
        if a.declaration_smoke { declaration_smoke_input(a,frames) }
        if a.sidebar_smoke { sidebar_smoke_input(a,frames) }
        if a.view_preference_smoke { view_preference_smoke_input(a,frames) }
        if a.source_view_smoke { source_view_smoke_input(a,frames) }
        if a.type_view_smoke { type_view_smoke_input(a,frames) }
        if a.import_view_smoke { import_view_smoke_input(a,frames) }
        if a.branch_smoke { branch_smoke_input(a,frames) }
        if a.store_folding_smoke { store_folding_smoke_input(a,frames) }
        if a.store_sidebar_smoke { store_sidebar_smoke_input(a,frames) }
        if a.parameter_inputs_smoke { parameter_inputs_smoke_input(a,frames) }
        if a.literals_smoke { literals_smoke_input(a,frames) }
        if a.explorer_smoke { explorer_smoke_input(a,frames) }
        if a.exploration_smoke { exploration_smoke_input(a,frames); catalog_explorer_smoke_input(a,frames) }
        profile_select(a)
        ui_frame(a); frames+=1
        when EXTENDED_MERMAID { cancel_hidden_diagrams(a.ui.frame) }
        dispatch_clock:=profile_navigation_dispatch(a)
        service_editor_tab_request(a)
        if dispatch_clock!=0 { a.profile.navigation.sample.dispatch_ms=(gfx.seconds()-dispatch_clock)*1000 }
        if profile_end(a) { break }
        if a.interaction_smoke { smoke_verify_project_open_input(a,frames-1) }
        service_pending_project_open(a)
        when ODIN_OS==.Linux { service_project_folder_picker(a) }
        if initial:=a.open_project_at; initial!="" { a.open_project_at=""; choose_project_directory(a,initial) }
        if a.interaction_smoke && smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.operator_smoke && operator_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.variable_smoke && variable_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.string_smoke && string_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.read_address_smoke && read_address_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.declaration_smoke && declaration_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.sidebar_smoke && sidebar_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.view_preference_smoke && view_preference_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.source_view_smoke && source_view_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.type_view_smoke && type_view_smoke_verify(a,frames-1) { break }
        if a.import_view_smoke && import_view_smoke_verify(a,frames-1) { break }
        if a.branch_smoke && branch_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.store_folding_smoke && store_folding_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.store_sidebar_smoke && store_sidebar_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.parameter_inputs_smoke && parameter_inputs_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.literals_smoke && literals_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.explorer_smoke && explorer_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.exploration_smoke { catalog_explorer_smoke_verify(a,frames-1) }
        if a.exploration_smoke && exploration_smoke_verify(a,frames-1) { capture_requested(a); break }
        if a.smoke_frames>0 && frames>=a.smoke_frames { if a.interaction_smoke || a.operator_smoke || a.variable_smoke || a.string_smoke || a.read_address_smoke || a.declaration_smoke || a.sidebar_smoke || a.view_preference_smoke || a.source_view_smoke || a.type_view_smoke || a.import_view_smoke || a.branch_smoke || a.store_folding_smoke || a.store_sidebar_smoke || a.parameter_inputs_smoke || a.literals_smoke || a.explorer_smoke || a.exploration_smoke { smoke_expect(false,"Timed out waiting for smoke test") }; capture_requested(a); break }
        runtime.free_all(context.temp_allocator)
    }
    if startup_run_is_automated(a) && !gfx.close_requested() {
        if err:=save_editor_on_leave(a); err!="" { fmt.eprintln(err) }
    }
    if !startup_run_is_automated(a) {
        if err:=save_window_placement(a.settings_root,gfx.window_placement()); err!="" { fmt.eprintln(err) }
    }
}
