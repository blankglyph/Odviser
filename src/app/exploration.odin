package main

import "core:os"

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:thread"
import e "../engine"
import gfx "../desktop"

// Explorer visibility is a workspace preference. Test visibility also
// selects a Memory analysis, even when background preload is disabled.
// All three filters operate on the existing index.
catalog_visibility_changed :: proc(a:^Editor) {
    if b:=a.state_explorer.build; b!=nil && !state_build_current(a,b) { invalidate_state(a,false) }
    a.persistence.workspace_dirty=true
    a.catalog_reset_scroll=true
    v:=&a.cleanup_review
    if v.ready && v.tests!=a.include_tests || v.pending!=nil && v.pending.tests!=a.include_tests {
        dismiss_cleanup_review(v)
    }
    if a.view_mode==.Relationships { reload_relationship_view(a) }
}

projection_options :: proc(a:^Editor) -> e.Projection_Options {
    return {include_dependencies=a.include_dependencies,include_tests=a.include_tests,include_inactive=a.show_inactive,
            depth=max(1,a.relation_depth),relationship_filters=a.relationship_filters}
}

package_relationship_view :: proc(a:^Editor) -> bool {
    return !a.relation_overview && a.relation_kind==.Import
}

available_relationship_filters :: proc(a:^Editor) -> e.Relationship_Filter {
    if package_relationship_view(a) { return {.Import} }
    return e.ALL_RELATIONSHIP_CATEGORIES-{.Import}
}

configured_relationship_filters :: proc(a:^Editor) -> e.Relationship_Filter {
    if filters,custom:=a.relationship_filters.(e.Relationship_Filter); custom { return filters }
    if a.relation_overview { return e.ALL_RELATIONSHIP_CATEGORIES }
    return {e.relationship_category(a.relation_kind)}
}

active_relationship_filters :: proc(a:^Editor) -> e.Relationship_Filter {
    if package_relationship_view(a) { return {.Import} }
    return configured_relationship_filters(a) & available_relationship_filters(a)
}

// A suspended map still has live tab controls. Only the projection needs
// the new catalog. Call paths have a separate toolbar without edge filters.
relationship_controls_available :: proc(a:^Editor,grouping:=false) -> bool {
    if a.view_mode!=.Relationships || package_relationship_view(a) { return false }
    if a.viewing { return grouping || !call_path_active(a) }
    if len(a.tabs.items)==0 { return false }
    tab:=a.tabs.items[a.tabs.active]
    if !tab.refreshing { return false }
    graph,ok:=tab.workspace_tab.graph.?
    return grouping || !ok || graph.kind!=.CallPath
}

// Neighborhood projections merge declarations by key. A missing key would
// synthesize an unresolved card, and a duplicate would pick the first row.
// Allow a sole inactive declaration as well as a unique active target.
relationship_target :: proc(c:^e.Catalog,key:string) -> ^e.Catalog_Entry {
    if c==nil || key=="" { return nil }
    if entry:=e.unique_active_catalog_entry(c,key); entry!=nil { return entry }
    found:^e.Catalog_Entry
    for &entry in c.entries {
        if entry.key!=key { continue }
        if found!=nil { return nil }
        found=&entry
    }
    return found
}

relationship_projection_options :: proc(a:^Editor) -> e.Projection_Options {
    options:=projection_options(a)
    // The package projection includes both resolved and unresolved imports.
    if package_relationship_view(a) { options.relationship_filters=nil }
    else { options.relationship_filters=active_relationship_filters(a) }
    return options
}

set_relationship_filters :: proc(a:^Editor,filters:e.Relationship_Filter) {
    if !relationship_controls_available(a) { return }
    a.relationship_filters=filters & available_relationship_filters(a)
    a.persistence.workspace_dirty=true
    g:=current_graph(a)
    if g==nil { return }
    selected_key:=""
    if node:=e.node_by_id(g,a.selected); node!=nil { selected_key=node.callee }
    reload_relationship_view(a)
    if selected_key!="" {
        for node in a.view.nodes {
            if node.callee==selected_key {
                a.selected=node.id
                a.selection[node.id]=true
                break
            }
        }
    }
}

capture_editor :: proc(a:^Editor,path:string) -> bool {
    if err:=editor_output_error(a,path); err!="" { set_status(a,"%s: %s",path,err); return false }
    png:=gfx.screenshot_png()
    if len(png)==0 { a.status="Could not encode screenshot."; return false }
    if err:=write_diagnostic(a,path,png); err!="" { set_status(a,"%s: %s",path,err); return false }
    return true
}

capture_requested :: proc(a:^Editor) {
    if a.screenshot!="" && !capture_editor(a,a.screenshot) { fmt.eprintln(a.status); os.exit(2) }
}

frame_relationship_view :: proc(a:^Editor,focus:string) {
    frame_graph(a,false)
    g:=current_graph(a); if g==nil { return }
    // Fit all can shrink large maps below the file text visibility threshold.
    if len(a.package_cards)>0 && !a.compact_packages && g.zoom<0.6 {
        for node in g.nodes {
            if node.id not_in a.package_cards || focus!="" && node.callee!=focus { continue }
            g.zoom=0.8
            g.pan=(e.Vec2{40,84}-e.Vec2{a.canvas.width,a.canvas.height}/2)/g.zoom-node.position
            return
        }
    }
    if focus=="" || g.zoom>=0.45 { return }
    for &node in g.nodes { if node.callee==focus {
        // Keep the starting neighborhood readable; Fit all remains available
        // for the complete graph, and pan/zoom reveals further neighbors.
        g.zoom=0.7
        size:=relationship_card_size(&node,a.package_cards)
        g.pan={-a.canvas.width*0.25/g.zoom-node.position[0]-size.x/2,-node.position[1]-size.y/2}
        return
    } }
}

// A restored projection can use newer filters than the saved bookmark.
relationship_view_key :: proc(a:^Editor) -> string {
    key:string
    // Keep layouts saved with older filter sets reachable.
    filters:=configured_relationship_filters(a)
    if package_relationship_view(a) && .Import not_in filters { filters={.Import} }
    if a.relation_overview {
        key=fmt.tprintf("overview:v4:%s:dependencies=%v:tests=%v:inactive=%v:depth=%d:filters=%v",a.relation_focus,a.include_dependencies,a.include_tests,a.show_inactive,max(1,a.relation_depth),filters)
    } else {
        version:=5 if package_relationship_view(a) else 4
        key=fmt.tprintf("relationships:v%d:%v:%s:%v:%v:%v:%d:filters=%v",version,a.relation_kind,a.relation_focus,a.include_dependencies,a.include_tests,a.show_inactive,max(1,a.relation_depth),filters)
    }
    if package_relationship_view(a) && a.compact_packages { key=fmt.tprintf("%s|compact-packages-v2",key) }
    return retain_bookmark(a.view_key,key)
}

open_overview :: proc(a:^Editor,focus:="") {
    if a.view_mode!=.Relationships { a.status="Switch to Relationships to inspect dependencies."; return }
    if a.catalog==nil { return }
    store_view(a)
    a.relation_focus=strings.clone(focus); a.relation_overview=true
    a.view_key=relationship_view_key(a)
    clear(&a.navigation); mem.dynamic_arena_free_all(&a.view_arena)
    old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.view=e.overview_projection(a.catalog,focus,relationship_projection_options(a)); a.view.name="Relationship overview"
    context.allocator=old; a.viewing=true; a.scope=a.view.root_scope
    a.selected=0; a.inspect_id=0; clear(&a.selection); a.source_location={}
    if !restore_projected_layout(a) { frame_relationship_view(a,focus) }
    set_status(a,"Relationships: %d declarations / %d connections. Select a declaration to inspect its dependencies.",len(a.view.nodes),len(a.view.links))
}

// A project map can be opened from any view. Keep an existing declaration as
// the target of the local filters, even when its card is absent from this map.
open_project_relationships :: proc(a:^Editor,overview:bool,selection:View_Selection,entry:^e.Catalog_Entry) {
    if a.catalog==nil { return }
    leaving_package:=!overview && relation_view(a) && package_relationship_view(a) && a.relation_focus!=""
    if leaving_package { cancel_canvas_gesture(a) }
    _=begin_catalog_selection(a,.Relationships,entry,true)
    a.preferred_view_mode=.Relationships
    if entry==nil { a.visual_code_selection_unavailable=false }
    if overview { open_overview(a) } else { open_relations(a,.Import) }
    // Keep saved card positions, but show the whole map even if it was zoomed in.
    if leaving_package { frame_graph(a,false) }
    if entry!=nil { retain_view_selection(a,selection) }
}

open_declaration_relationships :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if entry==nil { return }
    if entry.kind==.Package { open_relations(a,.Import,entry.key,keep_filters=true) } else { open_overview(a,entry.key) }
    select_relationship_focus(a,entry)
}

// The focus belongs to the workspace. Canvas selection can move to a neighbor
// or be cleared while the focus is still the subject of the active tab.
relationship_workspace_entry :: proc(a:^Editor) -> ^e.Catalog_Entry {
    if a.catalog==nil { return nil }
    if a.relation_focus=="" { return selected_catalog_entry(a) }
    if entry:=selected_catalog_entry(a); entry!=nil && entry.key==a.relation_focus { return entry }
    if len(a.view.nodes)>0 && a.view.nodes[0].callee==a.relation_focus {
        node:=a.view.nodes[0]
        if entry:=view_selection_entry(a,{entry_key=node.callee,entry_source=node.source}); entry!=nil { return entry }
    }
    return e.catalog_entry(a.catalog,a.relation_focus)
}

reload_relationship_view :: proc(a:^Editor) {
    if a.view_mode!=.Relationships || !a.viewing { return }
    if call_path_active(a) { _=open_call_query(a,a.call_query); return }
    focus:=strings.clone(a.relation_focus)
    if a.relation_overview { open_overview(a,focus) } else { open_relations(a,a.relation_kind,focus,keep_filters=true) }
}

save_workspace :: proc(a:^Editor) {
    if err:=save_editor(a); err!="" { a.status=err; return }
    if !a.explore_only { a.status="Project saved"; return }
    a.pending_catalog_root=a.root
    a.status="Workspace saved. Source catalog export pending."
    service_pending_catalog_save(a)
}

service_pending_catalog_save :: proc(a:^Editor,leaving:=false) -> string {
    if a.pending_catalog_root=="" { return "" }
    ready,err:=try_catalog_export(a,leaving)
    if !ready && err=="" { return "" }
    // Consume once, including failures. A later Save explicitly retries;
    // an unwritable destination must not trigger a write on every frame.
    discard_catalog_export(a)
    a.pending_catalog_root=""
    a.catalog_retries=0
    if err!="" {
        set_status(a,"Could not save the source catalog. %s",err)
        return a.status
    }
    if a.persistence.document_failed || a.persistence.workspace_failed || a.dirty || a.persistence.workspace_dirty {
        a.status="Source catalog saved. Workspace changes remain unsaved."
    } else if review_draft_pending(a) {
        a.status="Workspace and source catalog saved. Memory review draft remains unsaved."
    } else { a.status="Workspace and source catalog saved" }
    return ""
}

// Publication makes declarations and relationships immutable. Export directly
// from the job, without installing tabs, requesting ASTs or starting Memory.
try_catalog_export :: proc(a:^Editor,leaving:bool) -> (completed:bool,err:string) {
    root:=a.pending_catalog_root
    if !a.explore_only || a.protected_project || root!=a.root {
        return false,"The requested workspace is no longer active."
    }
    for {
        w:=a.catalog_export
        if w!=nil && !thread.is_done(w.worker) {
            if !leaving { return false,"" }
            thread.join(w.worker)
        }
        catalog:=a.catalog
        job:=a.index_job
        stale_syntax:=false
        if job!=nil {
            if job.kind!=.Index || job.root!=root { return false,"The index belongs to a different workspace." }
            if e.is_stopping(job) { return false,"Indexing was cancelled." }
            if !e.job_preview_ready(job) {
                if !leaving { return false,"" }
                if job.worker==nil { return false,"The index worker is unavailable." }
                thread.join(job.worker)
                if !e.job_preview_ready(job) { return false,"Indexing ended without a catalog." }
            }
            if e.job_done(job) {
                if job.catalog.cancelled || e.is_stopping(job) { return false,"Indexing was cancelled." }
                if job.exit_code!=0 { return false,fmt.aprintf("Indexing failed (exit code %d).",job.exit_code) }
                stale_syntax=job.syntax.stale
            }
            catalog=&job.catalog
        }
        if !e.project_root_current(a.persistence.owner) { return false,e.ROOT_CHANGED }
        if catalog==nil { return false,"No source catalog is available." }
        if catalog.cancelled { return false,"Indexing was cancelled." }
        if catalog.root=="" || !same_path(catalog.root,root) { return false,"The catalog belongs to a different workspace." }
        if catalog.unreadable_source!="" { return false,fmt.aprintf("Indexing could not read %s.",catalog.unreadable_source) }
        if w!=nil && w.catalog!=catalog { return false,"The catalog changed during export." }
        if w!=nil && w.err!="" { return false,strings.clone(w.err) }
        stale_syntax=stale_syntax || catalog.syntax_stale
        rebuild:=stale_syntax || w!=nil && w.changed
        // A focus or handoff scan may already know that this snapshot is
        // obsolete. On leave a pending scan need not block our own check.
        if a.scan_job!=nil {
            if e.job_done(a.scan_job) { rebuild=rebuild || a.scan_job.changed_sources>0 }
            else if !leaving { return false,"" }
        }
        // Without full notification coverage, a completed comparison may
        // have waited in the event queue. Check again immediately before
        // validating the current configuration and publishing.
        if !rebuild && w!=nil && w.guard.incomplete {
            changed,check_err:=catalog_source_check(catalog)
            if check_err!="" { return false,strings.clone(check_err) }
            rebuild=changed
        }
        signature,config_err:=current_catalog_signature(a,catalog.root)
        if config_err!="" { return false,config_err }
        rebuild=rebuild || catalog.analysis_configuration!=signature
        if !rebuild && w==nil {
            start_catalog_export(a,catalog)
            if !leaving { return false,"" }
            continue
        }
        if !rebuild && !e.guard_changed(&w.guard) {
            if job!=nil && e.is_stopping(job) { return false,"Indexing was cancelled." }
            return true,publish_catalog_export(root,w.tmp,w.owner)
        }
        // Count across frames as well as synchronous close/switch attempts.
        // Recheck a notification without re-encoding or reindexing unless
        // content or settings actually changed.
        if a.catalog_retries>=3 { return false,"Source or settings kept changing. Save again when changes finish." }
        a.catalog_retries+=1
        if rebuild { refresh_index(a,ignore_cache=stale_syntax) }
        else { start_catalog_export(a,catalog) }
        if !leaving { return false,"" }
    }
}

current_catalog_signature :: proc(a:^Editor,canonical_root:string,for_export:=true) -> (u64,string) {
    context.allocator=context.temp_allocator
    config,err:=editor_index_config(a)
    if err!="" { return 0,err }
    if for_export && a.persistence.scope_unreadable { return 0,"Cannot verify analysis exclusions for catalog export." }
    resolved:=e.resolved_config(a.root,config)
    return e.analysis_signature(e.index_cache_signature(canonical_root,&resolved),&resolved),""
}
