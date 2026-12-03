package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import e "../engine"
import ui "../ui"

// All entry points share project switching, including the native picker and
// the folder browser used on other platforms.
open_project_directory :: proc(a:^Editor,path:string,saved_selection:^Startup_Project_Selection=nil) -> bool {
    root:=e.absolute_path(path)
    exploring:=requires_exploration(a.local_root,root)
    workspace:=exploration_workspace_for_source(a.local_root,root)
    if saved_selection!=nil {
        choice:=normalize_startup_project(a.local_root,saved_selection^)
        if !same_path(root,choice.root) || !startup_project_selection_valid(a.local_root,choice) {
            a.status=fmt.aprintf("Cannot reopen the saved location: %s",root); return false
        }
        root=choice.root; exploring=choice.explore_only
        workspace=workspace_for_selection(a,choice) if exploring else root
    }
    if !os.is_directory(root) { a.status=fmt.aprintf("Folder not found: %s",root); return false }
    same_root:=same_path(root,a.root)
    if exploring || saved_selection!=nil {
        same_root=same_root && a.explore_only==exploring && (!exploring || same_path(workspace,a.workspace_root))
    }
    if same_root { a.popup=.None; return true }
    // Decode into scratch memory; install_project keeps a compact copy, so
    // switching projects frees everything the previous document used.
    heap:=runtime.default_context().allocator
    staging:=new(mem.Dynamic_Arena,heap); mem.dynamic_arena_init(staging,heap,heap)
    defer { destroy_arena(staging); free(staging,heap) }
    session:=context.allocator
    p:e.Project; err:string
    {
        context.allocator=mem.dynamic_arena_allocator(staging)
        if !exploring { p,err=e.load_project(root) }
        if err=="" && p.exploration_source!="" {
            workspace=root; root=strings.clone(source_for_project_folder(a.local_root,workspace,&p),session); exploring=true
            p,err=load_exploration_workspace(a,root,workspace)
        } else if exploring { p,err=load_exploration_workspace(a,root,workspace) }
        err=strings.clone(err,session)
    }
    if err!="" && (exploring || os.exists(e.project_path(root))) { a.status=err; return false }
    if save_error:=save_editor_on_leave(a); save_error!="" { a.status=save_error; return false }

    // Retire jobs before exposing another project: an old indexing result or
    // process output must never appear in the newly opened workspace.
    clear_editor_tabs(a)
    invalidate_catalog_tree_cache(&a.catalog_tree_cache)
    a.save_catalog_pending=false
    a.workspace_memory_to_restore=nil
    a.catalog=nil
    e.destroy_job(a.index_job); a.index_job=nil
    e.destroy_syntax_store(&a.syntax_store)
    e.destroy_job(a.process_job); a.process_job=nil
    stop_source_scan(a); a.syntax_retry=false
    clear_editor_history(a)
    a.files=nil; a.diagnostics=nil; a.view={}; a.relationship_files={}
    mem.dynamic_arena_free_all(&a.generated_arena)
    mem.dynamic_arena_free_all(&a.view_arena)
    if !install_project(a,p) { a.status="Cannot prepare the project document"; return false }
    a.root=strings.clone(root); a.workspace_root=strings.clone(workspace); a.explore_only=exploring
    a.dirty=false; a.protected_project=false; a.viewing=false
    a.view_mode=a.preferred_view_mode; a.visual_code_selection_unavailable=false; a.mode_views={}; a.visual_code_root_key=""; a.visual_code_root_source={}; a.body_entry_key=""; a.body_source={}
    a.source_location={}; clear_source_text(a); a.view_key=""; a.entry_key=""; a.catalog_selected_index=-1
    set_source_view_content(a,{})
    a.source_view_selection={}
    a.type_view={}
    a.import_view={}
    forget_view_selection(a)
    a.relation_focus=""; a.relation_overview=false; a.relationship_filters=nil
    a.active_graph=0; a.scope=0; a.selected=0; a.inspect_id=0
    a.node_input_edit={}; a.node_name_edit={}; a.node_string_edit={}; a.node_type_edit={}; a.node_control_hover=false; a.operator_node=0
    ui.set_focus(&a.ui,0)
    a.ui.autoscroll={}
    clear(&a.selection); clear(&a.navigation); clear(&a.move_positions)
    a.moving=false; a.box_select=false; a.box_armed=false; a.grab=false
    a.cutting=false; a.lazy=false; a.drag_catalog=false; a.splitter=.None
    a.wire_node=0; a.wire_socket=0; a.pending_node=0; a.pending_socket=0; a.replace_id=0
    a.tab_scroll=0; a.catalog_scroll=0; a.source_scroll=0; a.source_tab=0
    clear_catalog_tree_expansion(&a.catalog_expanded); a.catalog_reset_scroll=true; a.catalog_filter_hash=0
    clear_catalog_tree_expansion(&a.catalog_filter_expanded)
    a.catalog_click_key=""; a.click_node=0; a.pending_click_node=0
    a.catalog_browse_key=""; a.catalog_browse_directory=""
    a.catalog_reveal_workspace=false; a.catalog_revealed_workspace={}
    a.explorer_context_selection={}
    a.explorer_selected_path=""; a.explorer_context_path=""; a.explorer_reveal_path=""; a.explorer_error=""
    text_set(&a.query,""); text_set(&a.filter_package,""); text_set(&a.filter_tag,"")
    a.hidden_catalog_kinds={}; a.favorite_only=false; a.show_inactive=false
    e.set_default_odin_root(&a.project.config)
    if p.workspace.left_width>0 {
        a.left_width=p.workspace.left_width; a.right_width=p.workspace.right_width; a.bottom_height=p.workspace.bottom_height
    }
    if len(p.graphs)>0 {
        id:=p.workspace.active_graph
        if e.graph_by_id(&a.project,id)==nil { id=p.graphs[len(p.graphs)-1].id }
        open_graph(a,id)
    }
    if a.preferred_view_mode!=.VisualCode { a.view_mode=a.preferred_view_mode; a.viewing=false }
    a.framed=false; a.popup=.None
    fill_settings(a); refresh_index(a)
    load_editor_workspace(a)
    if err:=remember_startup_project(a); err!="" { fmt.eprintln(err) }
    return true
}

choose_project_directory :: proc(a:^Editor) {
    when ODIN_OS==.Windows {
        path,err:=pick_project_folder(a.root)
        // Releases can arrive while Windows owns the modal message loop.
        a.ui.mouse_down_bits={}; a.ui.key_down_bits={}; ui.set_focus(&a.ui,0)
        if err!="" { a.status=err; return }
        if path!="" { _=open_project_directory(a,path) }
    } else {
        browse_project_folder(a,a.root); a.popup=.ProjectFolder
    }
}

browse_project_folder :: proc(a:^Editor,path:string) {
    a.folder_path=e.absolute_path(path); clear(&a.folder_names); a.folder_error=""
    entries,err:=os.read_all_directory_by_path(a.folder_path,context.temp_allocator)
    if err!=nil { a.folder_error=fmt.aprintf("Cannot list folder: %v",err); return }
    for entry in entries {
        if entry.name!="." && entry.name!=".." && os.is_directory(entry.fullpath) {
            append(&a.folder_names,strings.clone(entry.name))
        }
    }
    slice.sort(a.folder_names[:])
    ui.get_container(&a.ui,popup_title(.ProjectFolder)).scroll={}
}

project_folder_ui :: proc(a:^Editor) {
    ctx:=&a.ui
    row(ctx,24); ui.label(ctx,"Choose a project folder")
    row(ctx,60); ui.text(ctx,a.folder_path)
    columns(ctx,3)
    if button(ctx,"Parent folder") { browse_project_folder(a,filepath.dir(a.folder_path)); return }
    if button(ctx,"Home folder") {
        home,err:=os.user_home_dir(context.temp_allocator)
        if err==nil { browse_project_folder(a,home) }; return
    }
    if button(ctx,"Open this folder") { _=open_project_directory(a,a.folder_path); return }
    if a.folder_error!="" { row(ctx,50); ui.text(ctx,a.folder_error) }
    if len(a.folder_names)==0 && a.folder_error=="" { row(ctx,24); ui.label(ctx,"No subfolders. You can open this folder.") }
    for name in a.folder_names {
        row(ctx,26); ui_id(ctx,name); clicked:=button(ctx,e.cat(name," /")); ui.pop_id(ctx)
        if clicked { browse_project_folder(a,e.join_path(a.folder_path,name)); return }
    }
}
