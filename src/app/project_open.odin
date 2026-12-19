package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import gfx "../desktop"
import e "../engine"
import ui "../ui"

initialize_editor_workspace :: proc(a:^Editor) {
    // A delayed Memory click from the previous project must never match
    // a new job just because both were the first build in their workspace.
    a.workspace={cleanup_review={generation=a.cleanup_review.generation}}
    heap:=runtime.default_context().allocator
    a.catalog_expanded.states=make(map[string]bool,heap)
    a.catalog_filter_expanded.states=make(map[string]bool,heap)
    a.catalog_selected_index=-1
    a.definition_links_enabled=true; a.group_by_file=true; a.compact_packages=true; a.relation_depth=1
    a.left_width=275; a.right_width=285; a.bottom_height=210; a.graph_sidebar_width=GRAPH_SIDEBAR_WIDTH
}

apply_project_defaults :: proc(a:^Editor) {
    a.persistence.session_only=a.protected_project || a.local_root!="" && !metadata_writable(a.root,a.persistence.owner)
    e.set_default_odin_root(&a.project.config)
    fill_settings(a)
    layout:=a.project.workspace
    if layout.left_width>0 { a.left_width=layout.left_width }
    if layout.right_width>0 { a.right_width=layout.right_width }
    if layout.bottom_height>0 { a.bottom_height=layout.bottom_height }
    a.initial_navigation=len(a.project.graphs)==0
    if !a.initial_navigation {
        id:=layout.active_graph
        if e.graph_by_id(&a.project,id)==nil { id=a.project.graphs[len(a.project.graphs)-1].id }
        open_graph(a,id)
        if !a.explore_only { _=generate_project(a,false) }
    }
}

// No worker may still be reading the catalog when its job arena is released.
release_editor_workspace :: proc(a:^Editor) {
    // Keep command-line options, but discard samples and navigation sites
    // that refer to the outgoing catalog.
    p:=&a.profile
    delete(p.samples); delete(p.navigation.samples); delete(p.loading_frames)
    p^={count=p.count,output=p.output,procedure=p.procedure,memory=p.memory,navigation={procedure=p.navigation.procedure}}
    clear_editor_tabs(a)
    discard_catalog_export(a)
    stop_source_scan(a)
    e.destroy_job(a.process_job)
    e.destroy_job(a.index_job)
    e.destroy_syntax_store(&a.syntax_store)
    clear_editor_history(a)
    source_buffer_release(&a.markdown_inventory)
    source_buffer_release(&a.documentation_preview.buffer)
    release_source_state(a); delete(a.source_history.entries)
    destroy_source_outline(&a.source_outline); delete(a.source_links.targets)
    destroy_memory_view(&a.memory_view)
    e.release_project_root(&a.persistence.owner)
    destroy_catalog_tree_cache(&a.catalog_tree_cache)
    clear_catalog_tree_expansion(&a.catalog_expanded); delete(a.catalog_expanded.states)
    clear_catalog_tree_expansion(&a.catalog_filter_expanded); delete(a.catalog_filter_expanded.states)
    clear(&a.selection)
    mem.dynamic_arena_free_all(&a.generated_arena)
    mem.dynamic_arena_free_all(&a.view_arena)
}

// All entry points share project switching, including the native picker and
// the folder browser used on other platforms.
open_project_directory :: proc(a:^Editor,path:string,confirm:=gfx.confirm_discard_changes) -> bool {
    root:=e.absolute_path(path)
    exploring,protected:=false,false
    revision:e.Exploration_Revision
    if err:=validate_project_open(root); err!="" { set_status(a,"%s",err); return false }
    owner:=e.capture_project_root(root)
    defer e.release_project_root(&owner)
    // Decode directly into a candidate document arena. Until the switch is
    // committed, every early return leaves the live document intact.
    heap:=runtime.default_context().allocator
    staging:=new(mem.Dynamic_Arena,heap); mem.dynamic_arena_init(staging,heap,heap)
    defer if staging!=nil { destroy_arena(staging); free(staging,heap) }
    session:=context.allocator
    p:e.Project; err:string
    {
        context.allocator=mem.dynamic_arena_allocator(staging)
        p,err=load_editor_project(root,&exploring,&protected,&revision)
        err=strings.clone(err,session)
    }
    if err!="" { a.status=err; return false }
    reopening:=same_path(root,a.root) && exploring==a.explore_only && e.project_root_current(a.persistence.owner)
    if reopening && !(a.protected_project && !protected) &&
       !a.persistence.workspace_failed && !a.persistence.workspace_unreadable &&
       (!a.persistence.revision.loaded || revision==a.persistence.revision) {
        a.popup=.None; return true
    }
    before:=a.persistence.revision
    if !allow_editor_leave(a,confirm) { return false }
    if owner.handle!={} && !e.project_root_current(owner) { a.status=e.ROOT_CHANGED; return false }
    // A workspace conflict can cause a same-folder reopen. Saving the
    // document on leave may have superseded the staged copy above.
    if reopening && before!=a.persistence.revision {
        // Live edits may borrow session data. Preserve the snapshot copy here.
        if !install_project(a,a.project) { a.status="Cannot prepare the project document"; return false }
        revision=a.persistence.revision
    } else {
        adopt_document(a,p,staging)
        staging=nil
    }
    // Both the requested path and recent menu can borrow the outgoing session.
    // Keep those strings through teardown without tying them to the document.
    incoming:=strings.clone(root,context.temp_allocator)
    recent:=a.recent_projects
    for &item in recent { item.root=strings.clone(item.root,context.temp_allocator) }
    release_editor_workspace(a)
    ui.reset_workspace(&a.ui)
    mem.dynamic_arena_free_all(&a.session_arena)
    a.recent_projects={}
    cache_recent_projects(a,recent)
    initialize_editor_workspace(a)
    a.root=strings.clone(incoming); a.explore_only=exploring; a.protected_project=protected
    a.persistence.owner=owner; a.persistence.owner.path=a.root; owner={}
    a.persistence.revision=revision
    apply_project_defaults(a)
    refresh_index(a)
    load_editor_workspace(a)
    if err:=remember_startup_project(a); err!="" { fmt.eprintln(err) }
    return true
}

service_pending_project_open :: proc(a:^Editor) {
    choice,ok:=a.pending_recent.?
    if !ok { return }
    a.pending_recent=nil
    // A folder can disappear while the menu is open. Only offer relocation
    // for a missing folder, never for a canceled switch or a load error.
    if open_project_directory(a,choice.root) || !recent_folder_missing(choice.root) { return }
    refresh_recent_projects(a)
    a.folder_path=choice.root
    a.popup=.MissingProject
    ui.get_container(&a.ui,popup_title(a.popup)).scroll={}
}

missing_project_ui :: proc(a:^Editor) {
    ctx:=&a.ui
    row(ctx); ui.text(ctx,"If you moved or renamed this folder, choose its new location.")
    width:=ui.get_layout(ctx).body.w-2*ctx.style.padding
    for line in ui.text_lines(ctx,a.folder_path,width) {
        row(ctx,ctx.text_height(ctx.style.font)); ui.caption(ctx,a.folder_path[line.start:line.end])
    }
    columns(ctx,2,30)
    if button(ctx,"Locate folder…") {
        parent:=filepath.dir(a.folder_path)
        a.open_project_at=parent if os.is_directory(parent) else a.root
        close_popup(a)
    }
    if button(ctx,"Close") { close_popup(a) }
}

choose_project_directory :: proc(a:^Editor,initial:string) {
    when ODIN_OS==.Windows {
        path,err:=pick_project_folder(initial)
        // Releases can arrive while Windows owns the modal message loop.
        a.ui.mouse_down_bits={}; a.ui.key_down_bits={}; ui.set_focus(&a.ui,0)
        if err!="" { a.status=err; return }
        if path!="" { _=open_project_directory(a,path) }
    } else when ODIN_OS==.Linux {
        if err:=gfx.start_folder_picker(initial,"Open project"); err!="" { set_status(a,"Cannot open the folder picker: %s",err) }
    } else {
        browse_project_folder(a,initial); a.popup=.ProjectFolder
    }
}

when ODIN_OS==.Linux {
    service_project_folder_picker :: proc(a:^Editor) {
        path,err,ready:=gfx.take_folder_picker_result()
        if !ready { return }
        if err!="" { set_status(a,"Cannot open the folder picker: %s",err); return }
        if path!="" { _=open_project_directory(a,path) }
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
    // Like Open Recent, switch after the active UI frame has finished.
    if button(ctx,"Open this folder") { a.pending_recent=Startup_Project_Selection{root=a.folder_path}; close_popup(a); return }
    if a.folder_error!="" { row(ctx,50); ui.text(ctx,a.folder_error) }
    if len(a.folder_names)==0 && a.folder_error=="" { row(ctx,24); ui.label(ctx,"No subfolders. You can open this folder.") }
    for name in a.folder_names {
        row(ctx,26); ui_id(ctx,name); clicked:=button(ctx,e.cat(name," /")); ui.pop_id(ctx)
        if clicked { browse_project_folder(a,e.join_path(a.folder_path,name)); return }
    }
}
