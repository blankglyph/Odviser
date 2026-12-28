package main

import "core:strings"
import "core:mem"
import e "../engine"

// Editors without local_root, such as most test editors, run without caches
// so tracked fixtures stay free of generated files.
editor_index_cache_path :: proc(a:^Editor) -> string {
    if a.protected_project || a.local_root=="" || e.validate_project_metadata(a.root)!="" { return "" }
    path:=e.index_cache_path(a.root)
    return path if e.validate_plain_path(path)=="" else ""
}

editor_memory_cache_path :: proc(a:^Editor) -> string {
    if a.protected_project || a.local_root=="" || e.validate_project_metadata(a.root)!="" { return "" }
    path:=e.memory_cache_path(a.root,a.include_tests)
    return path if e.validate_plain_path(path)=="" else ""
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
    refresh_index(a)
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

// Both a preview and its later syntax batch can sit unserviced after
// publication. Compare live settings at each handoff, never just at launch.
index_settings_current :: proc(a:^Editor,job:^e.Job) -> bool {
    signature,err:=current_catalog_signature(a,job.catalog.root,for_export=false)
    if err=="" && signature==job.catalog.analysis_configuration && same_path(a.root,job.catalog.root) { return true }
    restart_changed_index(a)
    return false
}

restart_changed_index :: proc(a:^Editor) {
    edit:=a.pending_index_edit
    refresh_index(a)
    if a.index_job!=nil { a.pending_index_edit=edit }
}

start_source_scan :: proc(a:^Editor,c:^e.Catalog) {
    a.scan_job=e.start_job(.Scan,a.root,c.analysis_settings,collect_markdown=true,sources=c.sources[:],imported_directories=c.imported_directories[:])
}

// Registration precedes enumeration. An unrelated write can also signal a
// directory, so only a content comparison can decide to rebuild. Recheck the
// guard after a scan, including changes made after the scan worker finished.
index_snapshot_current :: proc(a:^Editor,job:^e.Job,handoff:bool) -> bool {
    scanned:=false
    focus:=a.scan_for_focus
    if a.scan_job!=nil {
        if !e.job_done(a.scan_job) { return false }
        changed:=a.scan_job.changed_sources
        // Ignore changes can affect entire folders with no Odin files.
        if !e.same_git_ignore(job.catalog.git_ignore,a.scan_job.git_ignore) { changed+=1 }
        if changed==0 && a.scan_job.collect_markdown { set_markdown_paths(a,a.scan_job.markdown_paths[:]) }
        stop_source_scan(a)
        if changed>0 { restart_changed_index(a); return false }
        scanned=true
    }
    if (handoff || scanned) && job.owner.handle!={} && !e.project_root_current(job.owner) {
        refresh_index(a)
        return false
    }
    if !index_settings_current(a,job) { return false }
    if a.catalog==nil && !scanned && job.collect_markdown { set_markdown_paths(a,job.markdown_paths[:]) }
    if e.guard_changed(&job.source_guard) || handoff && !scanned && job.source_guard.incomplete {
        start_source_scan(a,&job.catalog)
        a.scan_for_focus=focus
        return false
    }
    return true
}

// Called each frame. Installs an index job's catalog as soon as it is published, and
// attaches its remaining syntax once the job finishes.
service_index_job :: proc(a:^Editor) {
    job:=a.index_job
    if job==nil || !e.job_preview_ready(job) || e.is_stopping(job) { return }
    done:=e.job_done(job)
    if done && job.exit_code!=0 { return }
    attach:=job.catalog.syntax_pending && done && (job.syntax_store==nil || job.full_syntax_requested)
    handoff:=a.catalog==nil || attach || done && !a.cache_result_reported
    if job.catalog.syntax_stale || done && job.syntax.stale {
        refresh_index(a,ignore_cache=true); return
    }
    if handoff || a.scan_job!=nil || e.guard_changed(&job.scope_guard) {
        if !index_snapshot_current(a,job,handoff) { return }
    }
    if a.catalog==nil {
        cache:=&a.catalog_tree_cache
        if cache.hierarchy_valid {
            // A visible preview filename may have no matching declarations.
            // Preserve it unless the user already filtered it out.
            if a.view_mode==.Source && a.source_view_content.whole_file {
                node,_:=catalog_tree_target(cache,catalog_workspace_selection(a))
                if node>=0 && cache.nodes[node].visible { a.catalog_reveal_workspace=true }
            }
            invalidate_catalog_tree_cache(cache)
        }
        a.catalog=&job.catalog
        refresh_preview_source(a)
        if idx:=a.catalog.ld_index; idx!=nil {
            files:=a.catalog.file_count+len(idx.files)
            if a.catalog.asm_index!=nil { files+=len(a.catalog.asm_index.files) }
            if a.catalog.c_index!=nil { files+=len(a.catalog.c_index.navigation.files) }
            set_status(a,"Indexed %d files including %d linker script%s",files,len(idx.files),"" if len(idx.files)==1 else "s")
        } else if idx:=a.catalog.asm_index; idx!=nil {
            c_files:=len(a.catalog.c_index.navigation.files) if a.catalog.c_index!=nil else 0
            set_status(a,"Indexed %d Odin files / %d C sources and headers / %d ASM files",a.catalog.file_count,c_files,len(idx.files))
        } else if idx:=a.catalog.c_index; idx!=nil {
            set_status(a,"Indexed %d Odin files / %d C sources and headers",a.catalog.file_count,len(idx.navigation.files))
        } else {
            set_status(a,"Indexed %d declarations in %d files",len(a.catalog.entries),a.catalog.file_count)
        }
        edit:=a.pending_index_edit; a.pending_index_edit={}
        if restore_editor_workspace(a) { return }
        install_index_view(a,restore_index_edit(a,edit))
    }
    if a.catalog==&job.catalog && attach {
        if job.syntax_store!=nil {
            for item in job.syntax.files { e.attach_stored_syntax(a.catalog,item) }
        } else { e.apply_catalog_syntax(a.catalog,&job.syntax) }
        // Links built while syntax was pending lacked definitions; rebuild them.
        a.source_links.ready=false
        if len(a.tabs.items)>0 {
            tab:=a.tabs.items[a.tabs.active]
            if tab.workspace_tab!=nil { install_workspace_tab(a,tab) }
        }
        if a.syntax_retry {
            initial,pane:=a.initial_navigation,a.source_tab
            a.syntax_retry=false; entry:^e.Catalog_Entry
            if a.syntax_retry_entry>=0 && a.syntax_retry_entry<len(a.catalog.entries) { entry=&a.catalog.entries[a.syntax_retry_entry] }
            if a.view_mode==.VisualCode {
                if a.syntax_retry_enter { enter_source_procedure(a,current_graph(a),entry) }
                else if entry!=nil && entry.kind==.Import { open_import_root(a,entry,a.syntax_retry_keep_navigation) }
                else if entry!=nil && entry.kind==.Type { open_type_root(a,entry,a.syntax_retry_keep_navigation) }
                else { open_body(a,entry,a.syntax_retry_keep_navigation) }
            }
            if initial { a.initial_navigation=false; a.source_tab=pane }
        }
    }
    if !a.cache_result_reported && done {
        a.cache_result_reported=true
        if job.cache_error!="" {
            a.persistence.index_failed=true
            set_status(a,"Indexed source. Could not save the index cache. %s",job.cache_error)
        }
    }
}

// Shared by first publication, refresh and a parked startup tab's first use.
// Install against the current live mode, which can change during discovery.
install_index_view :: proc(a:^Editor,restored_edit:bool) {
    if len(a.tabs.items)>0 {
        tab:=a.tabs.items[a.tabs.active]
        if restored_edit { drop_refresh_bookmark(tab) }
        else if tab.workspace_tab!=nil && a.workspace_to_restore==nil {
            install_workspace_tab(a,tab)
            return
        }
    }
    initial:=a.initial_navigation
    pane:=a.source_tab
    if a.view_mode==.Relationships {
        if !strings.has_prefix(a.view_key,"relationships:path:") || !restore_call_query(a,a.call_query) {
            // A fresh tab has nil filters and inherits Imports. Reindexing
            // must never clear a live tab's explicit set (including empty).
            open_relations(a,.Import,keep_filters=true)
        }
    } else if !restored_edit && a.view_mode==.VisualCode && (a.explore_only || e.graph_by_id(&a.project,a.active_graph)==nil) {
        open_procedure_root(a)
    } else if a.view_mode==.Source && a.source_view_selection.kind==.Container && a.source_view_selection.container_kind==.File && !a.source_view_content.available {
        open_source(a,{file=a.source_view_selection.path,line=1})
    }
    if initial {
        // A type-only project may still be waiting for deferred syntax.
        a.initial_navigation=a.syntax_retry && a.view_mode==.VisualCode
        a.source_tab=pane
    }
}

// Focus is a validation boundary even on filesystems without notifications.
service_source_scan :: proc(a:^Editor,focused:bool) {
    regained:=focused && !a.window_was_focused; a.window_was_focused=focused
    job:=a.index_job
    if job==nil || a.catalog!=&job.catalog { return }
    if a.scan_for_focus && a.scan_job!=nil && e.job_done(a.scan_job) {
        if !index_snapshot_current(a,job,false) { return }
    }
    if !regained || a.scan_job!=nil || startup_run_is_automated(a) { return }
    if !index_settings_current(a,job) { return }
    _=e.guard_changed(&job.source_guard)
    start_source_scan(a,a.catalog)
    a.scan_for_focus=true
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

stop_source_scan :: proc(a:^Editor) { e.destroy_job(a.scan_job); a.scan_job=nil; a.scan_for_focus=false }
