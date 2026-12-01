package main

import "core:strings"
import "core:os"
import "core:mem"
import e "../engine"

project_index_cache_path :: proc(local,source,workspace:string) -> string {
    if !e.path_is_within(local,workspace) && os.exists(analysis_scope_path(local,source,workspace)) {
        cache:=e.index_cache_path(hashed_workspace(e.join_path(local,"build","memory-cache"),source))
        if e.validate_local_output(local,cache)!="" { return "" }
        return cache
    }
    return e.index_cache_path(workspace)
}

// Keep the reindex triggered by an external project's local scope settings
// in Odviser. The CLI and editor select the same catalog snapshot.
editor_index_cache_path :: proc(a:^Editor) -> string {
    if a.protected_project || a.workspace_root=="" || a.local_root=="" { return "" }
    path:=project_index_cache_path(a.local_root,a.root,a.workspace_root)
    if a.explore_only {
        if e.validate_exploration_workspace(a.local_root,a.root,a.workspace_root)!="" { return "" }
    } else if !e.path_is_within(a.local_root,a.workspace_root) || e.validate_local_output(a.local_root,path)!="" { return "" }
    return path
}

// An external project can keep its existing exploration layout in its own
// source folder. Keep this larger, rebuildable artifact under Odviser in
// that case. Explicit detached workspaces retain their own snapshots.
editor_memory_cache_path :: proc(a:^Editor) -> string {
    if a.protected_project || a.workspace_root=="" || a.local_root=="" { return "" }
    workspace:=a.workspace_root
    if a.explore_only {
        if e.validate_exploration_workspace(a.local_root,a.root,workspace)!="" { return "" }
        if !e.path_is_within(a.local_root,workspace) {
            workspace=hashed_workspace(e.join_path(a.local_root,"build","memory-cache"),a.root)
        }
    }
    path:=e.memory_cache_path(workspace,a.include_tests)
    if e.validate_local_output(a.local_root,path)!="" { return "" }
    return path
}

// Project-wide AST analyses need every file. Individual views request the
// selected file and the definitions they inspect.
catalog_syntax_ready :: proc(a:^Editor) -> bool { return a.catalog!=nil && !a.catalog.syntax_pending }

request_project_syntax :: proc(a:^Editor) -> bool {
    if catalog_syntax_ready(a) { return true }
    if a.catalog!=nil && a.index_job!=nil && a.catalog==&a.index_job.catalog { e.request_all_syntax(a.index_job) }
    return false
}

// A type or import edit needs the new declaration, but waiting for it inside
// the Apply button would prevent Source Explorer from painting the index.
Index_Edit_View :: struct {
    file,name:string, offset:int, kind:e.Catalog_Kind,
    pan,position:e.Vec2, zoom:f32, active_graph:e.Id,
}

reindex_declaration_view :: proc(a:^Editor,kind:e.Catalog_Kind,file:string,name:="",offset:=0) {
    allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    edit:=Index_Edit_View{kind=kind,file=strings.clone(file,allocator),name=strings.clone(name,allocator),offset=offset,
                          pan=a.view.pan,position=a.view.nodes[0].position,zoom=a.view.zoom,active_graph=a.active_graph}
    refresh_index(a,restart=true)
    a.type_view={}; a.import_view={}
    if a.index_job!=nil { a.pending_index_edit=edit }
}

restore_index_edit :: proc(a:^Editor,edit:Index_Edit_View) -> bool {
    if edit.file=="" || a.view_mode!=.VisualCode || a.viewing || a.active_graph!=edit.active_graph { return false }
    for &entry in a.catalog.entries {
        if entry.kind!=edit.kind || entry.source.file!=edit.file { continue }
        if edit.kind==.Type && entry.name==edit.name { open_type_root(a,&entry) }
        else if edit.kind==.Import && entry.source.offset==edit.offset { open_import_root(a,&entry) }
        else { continue }
        if a.viewing && len(a.view.nodes)>0 {
            a.view.pan=edit.pan; a.view.zoom=edit.zoom; a.view.nodes[0].position=edit.position
        }
        return true
    }
    return false
}

// Called each frame. Installs an index job's catalog as soon as it is published, and
// attaches its remaining syntax once the job finishes.
service_index_job :: proc(a:^Editor) {
    job:=a.index_job
    if job==nil { return }
    if a.catalog==nil && e.job_preview_ready(job) {
        a.catalog=&job.catalog; set_status(a,"Indexed %d declarations in %d files",len(a.catalog.entries),a.catalog.file_count)
        a.source_changes=0
        edit:=a.pending_index_edit; a.pending_index_edit={}
        if restore_editor_workspace(a) { return }
        restored:=restore_index_edit(a,edit)
        if a.view_mode==.Relationships {
            if !strings.has_prefix(a.view_key,"relationships:path:") || !open_call_query(a,a.call_query) { open_relations(a,.Import) }
        }
        else if !restored && a.view_mode==.VisualCode && (a.explore_only || e.graph_by_id(&a.project,a.active_graph)==nil) {
            open_procedure_root(a)
        }
        else if a.view_mode==.Source && a.source_view_selection.kind==.Container && a.source_view_selection.container_kind==.File && !a.source_view_content.available {
            open_source(a,{file=a.source_view_selection.path,line=1})
        }
    }
    if a.catalog==&job.catalog && a.catalog.syntax_stale {
        refresh_index(a,ignore_cache=true,restart=true); return
    }
    if a.catalog==&job.catalog && a.catalog.syntax_pending && e.job_done(job) && (job.syntax_store==nil || job.full_syntax_requested) {
        if job.exit_code!=0 { return }
        if job.syntax.stale {
            // Rebuild from source without deleting a snapshot another editor may have saved.
            refresh_index(a,ignore_cache=true); a.status="Source changed while indexing; indexing again..."; return
        }
        if job.syntax_store!=nil {
            for item in job.syntax.files { e.attach_stored_syntax(a.catalog,item) }
        } else { e.apply_catalog_syntax(a.catalog,&job.syntax) }
        // Links built while syntax was pending lacked definitions; rebuild them.
        a.source_links.ready=false
        if a.syntax_retry {
            a.syntax_retry=false; entry:^e.Catalog_Entry
            if a.syntax_retry_entry>=0 && a.syntax_retry_entry<len(a.catalog.entries) { entry=&a.catalog.entries[a.syntax_retry_entry] }
            if a.view_mode==.VisualCode {
                if a.syntax_retry_enter { enter_source_procedure(a,current_graph(a),entry) }
                else if entry!=nil && entry.kind==.Import { open_import_root(a,entry,a.syntax_retry_keep_navigation) }
                else if entry!=nil && entry.kind==.Type { open_type_root(a,entry,a.syntax_retry_keep_navigation) }
                else { open_body(a,entry,a.syntax_retry_keep_navigation) }
            }
        }
    }
    if !a.cache_result_reported && e.job_done(job) {
        a.cache_result_reported=true
        if job.cache_error!="" { set_status(a,"Indexed source. Could not save the index cache. %s",job.cache_error) }
    }
}

// When the window regains focus, compare source on disk with the installed catalog in
// the background, and offer a refresh if files were added, removed, or changed.
service_source_scan :: proc(a:^Editor,focused:bool) {
    regained:=focused && !a.window_was_focused; a.window_was_focused=focused
    if a.scan_job!=nil && e.job_done(a.scan_job) {
        changed:=a.scan_job.changed_sources; e.destroy_job(a.scan_job); a.scan_job=nil
        if a.catalog!=nil { a.source_changes=changed }
    }
    if !regained || a.scan_job!=nil || a.catalog==nil || startup_run_is_automated(a) { return }
    if a.index_job!=nil && !e.job_done(a.index_job) { return }
    a.scan_job=e.start_job(.Scan,a.root,a.catalog.analysis_settings,sources=a.catalog.sources[:])
}

// A session-owned catalog can satisfy this request directly from the selected
// source. Jobs without a session store still deliver the complete syntax batch.
wait_for_catalog_syntax :: proc(a:^Editor,entry:^e.Catalog_Entry,keep_navigation:=false,enter:=false) -> bool {
    if a.catalog==nil || !a.catalog.syntax_pending { return false }
    if a.catalog.syntax_store!=nil { return !e.ensure_entry_syntax(a.catalog,entry) }
    a.syntax_retry=true; a.syntax_retry_keep_navigation=keep_navigation; a.syntax_retry_enter=enter
    a.syntax_retry_entry=catalog_entry_index(a,entry)
    a.status="Loading source syntax; Visual Code opens when it is ready."
    return true
}

stop_source_scan :: proc(a:^Editor) { e.destroy_job(a.scan_job); a.scan_job=nil; a.source_changes=0 }
