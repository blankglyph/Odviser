package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Retaining both generations raises peak memory on dense projects. Keep
// the resident path available for explicit evaluation and editor tests.
MEMORY_RESIDENT_ROWS :: #config(ODVISER_MEMORY_ROWS,ODIN_TEST)

Cleanup_Review_View :: struct {
    catalog:^e.Catalog,
    pending:^Cleanup_Review_Build,
    rows:e.Memory_Row_Image,
    index_arena, result_arena:mem.Dynamic_Arena,
    ready, tests,cache_hit:bool,
    check_on_use:bool, // A retained preload may predate edits made before the first visit.
    index:e.Cleanup_Index,
    result:e.Cleanup_Findings,
    reset, finding, only:int,
    section:Cleanup_Section,
    counts:[Cleanup_Section]int,
    reset_scroll,reset_requested:bool,
    reset_timelines:[Cleanup_Section]Reset_Timeline,
    reset_horizontal_scroll:ui.Vec2,
    filter:Text_Buffer,
    // Overview page: one selected row in a section, and one selected site
    // in its details. site_reset is the reset that site belongs to, or -1.
    page:Memory_Page,
    scope:Memory_Scope_View,
    overview:e.Memory_Overview,
    generation:int,
    retained_site:Memory_Site_Identity,
    lookup:e.Memory_Evidence_Index,
    paths:map[e.Memory_Evidence_Selection]e.Memory_Evidence,
    overview_section:Overview_Section,
    using selection:Memory_List_Selection,
    lists:[Overview_Section]Memory_List,
    filter_menu:Memory_Filter_Menu,
    places:map[string]Memory_List_Place,
    reviews:Memory_Reviews,
    tracking:Tracking_View,
    field_alternatives:map[int]e.Memory_Field_Alternatives,
    show_limits,item_scroll:bool,
    list_top:i32, // where the Overview rows started last frame, from the panel's top
    section_counts:[Overview_Section]int,
    cached_subject:e.Memory_Reset_Subject,
    cached_allocator:int,
    evidence:e.Memory_Reset_Evidence,
    // Lifecycle band: the space it took last frame, the step it last scrolled
    // into view, and whether graph tabs list the whole path.
    lifecycle_offset:i32,
    lifecycle_reveal:Memory_Lifecycle_Reveal,
    lifecycle_unfolded:Memory_Path_Choice, // the path whose call chain is shown in full
    lifecycle_fold:Memory_Lifecycle_Fold,
    compare_paths:bool, compare_peer:int,
    handoff_route,handoff_row:int,
    handoff_stage:e.Handoff_Stage, choosing_channel:bool, channel_filter:Text_Buffer,
    invalidation:Memory_Invalidation_View,
    map_model:Memory_Map, // built in index_arena for the current generation
    map_pick:Memory_Map_Pick,
    outcome_table_all:bool, // the outcome table lists every caller
    warning_paths_all:bool, // a merged warning row lists every path
    path_steps_closed:bool,
}
Cleanup_Review_Build :: struct {
    previous_rows:^e.Memory_Row_Image,
    rows:e.Memory_Row_Image,
    owner:e.Project_Root,
    catalog:^e.Catalog,
    tests,stop:bool,
    progress:e.Memory_Progress,
    cache_path:string,
    cache_hit,stale,verify_only,verify_sources:bool,
    offer_sites,sites_ready,sites_limited:bool,
    sites:[dynamic]Memory_Source_Site,
    chosen_site:int, // one-based, UI thread only
    selecting_reset:bool,
    reset,only:int,
    reset_result:e.Cleanup_Findings,
    reset_arena:^mem.Dynamic_Arena,
    verification_started:bool, // atomic, set before the worker enumerates any source
    standalone,handoff_started:bool,
    guard:e.Source_Guard,
    read_only_cache,cache_failed:bool,
    arena:^mem.Dynamic_Arena,
    worker:^thread.Thread,
    index:e.Cleanup_Index,
    overview:e.Memory_Overview,
    lookup:e.Memory_Evidence_Index,
    map_model:Memory_Map,
}
verify_cleanup_sources :: proc(t:^thread.Thread) {
    job:=(^Cleanup_Review_Build)(t.data)
    sync.atomic_store(&job.verification_started,true)
    context.allocator=context.temp_allocator
    e.memory_progress_begin(&job.progress,.Checking)
    c:=job.catalog
    guard:^e.Source_Guard
    if job.standalone { guard=&job.guard }
    job.stale=e.count_changed_sources(c.root,&c.analysis_settings,c.sources[:],verify_content=true,
                                      imported_directories=c.imported_directories[:],stop=&job.stop,guard=guard)>0
}
cleanup_review_worker :: proc(t:^thread.Thread) {
    job:=(^Cleanup_Review_Build)(t.data)
    if job.selecting_reset {
        context.allocator=mem.dynamic_arena_allocator(job.reset_arena)
        job.index.stop=&job.stop
        job.reset_result=e.cleanup_findings(&job.index,job.reset,job.only)
        if job.verify_sources && !sync.atomic_load(&job.stop) { verify_cleanup_sources(t) }
        return
    }
    if job.verify_only { verify_cleanup_sources(t); return }
    context.allocator=mem.dynamic_arena_allocator(job.arena)
    key:u64
    inc:e.Memory_Increment
    defer { job.index.increment=nil; e.memory_finish_increment(&inc) }
    if job.cache_path!="" {
        key=e.memory_cache_key(job.catalog,job.tests)
        e.memory_progress_begin(&job.progress,.Loading)
        job.cache_hit=e.load_memory_cache(job.cache_path,key,&job.index,&job.overview,&job.stop)
        if !job.cache_hit {
            mem.dynamic_arena_free_all(job.arena)
            job.cache_hit=e.memory_prepare_increment(&inc,job.catalog,job.tests,job.cache_path,key,&job.index,&job.overview,&job.stop)
            if !job.cache_hit { mem.dynamic_arena_free_all(job.arena) }
        }
    }
    if sync.atomic_load(&job.stop) { return }
    if !job.cache_hit {
        increment:^e.Memory_Increment
        if inc.active && (!job.read_only_cache || len(inc.prior)>0 || len(inc.bodies)>0) { increment=&inc }
        image:^e.Memory_Row_Image
        when MEMORY_RESIDENT_ROWS { image=&job.rows }
        job.index=e.build_cleanup_index(job.catalog,job.tests,stop=&job.stop,progress=&job.progress,increment=increment,
                                        previous_rows=job.previous_rows,rows=image)
        if sync.atomic_load(&job.stop) { return }
        if job.offer_sites {
            publish_memory_sites(job)
            if job.stale || sync.atomic_load(&job.stop) { return }
        }
        job.overview=e.memory_overview(&job.index,job.catalog,progress=&job.progress,prepared=&job.lookup)
        job.index.stop=nil
    }
    if sync.atomic_load(&job.stop) { return }
    e.memory_progress_begin(&job.progress,.Preparing_Map)
    map_clock:=e.bench_now()
    if job.cache_hit { job.lookup=e.memory_evidence_index(&job.index,&job.overview) }
    job.map_model=build_memory_map(&job.index,&job.overview)
    e.bench_end(.map_build,map_clock)
    // Check the source snapshot after the expensive work, on both hits and
    // misses. A read-only project still needs validation without a cache.
    if sync.atomic_load(&job.stop) { return }
    if job.verify_sources { verify_cleanup_sources(t) }
    if job.stale || sync.atomic_load(&job.stop) { return }
    if !job.cache_hit && job.cache_path!="" && !job.read_only_cache {
        e.memory_progress_begin(&job.progress,.Saving)
        job.cache_failed= !e.save_memory_cache(job.cache_path,key,&job.index,&job.overview,&job.stop,job.owner)
    }
}
cleanup_review_loading_text :: proc(v:^Cleanup_Review_View)->string {
    if v.pending==nil { return "Waiting for the project index…" }
    if sync.atomic_load(&v.pending.stop) { return "Stopping memory analysis…" }
    if v.pending.selecting_reset { return "Tracing reset references…" }
    return memory_progress_label(e.memory_progress_snapshot(&v.pending.progress).stage)
}
memory_overview_available :: proc(a:^Editor) -> bool {
    return a.catalog!=nil || a.workspace_to_restore==nil && a.index_job!=nil && !e.job_done(a.index_job)
}

Memory_Page :: enum { Overview, Resets, Map, Handoffs, Invalidation }
Overview_Section :: enum { Warnings, Allocators, Owners, Procedures, Notes, Borrows, Types }
cleanup_tab_active :: proc(a:^Editor) -> bool {
    return a.tabs.active>=0 && a.tabs.active<len(a.tabs.items) && a.tabs.items[a.tabs.active].map_kind==.MemoryOverview
}
// Closing a tab must not join a running analysis on the event thread.
// Catalog destruction uses clear_cleanup_review to retire its reader first.
dismiss_cleanup_review :: proc(v:^Cleanup_Review_View) {
    if job:=v.pending; job!=nil { sync.atomic_store(&job.stop,true); return }
    clear_cleanup_review(v)
}
reap_cleanup_review :: proc(v:^Cleanup_Review_View) {
    if job:=v.pending; job!=nil && sync.atomic_load(&job.stop) && thread.is_done(job.worker) { clear_cleanup_review(v) }
}
clear_cleanup_review :: proc(v:^Cleanup_Review_View,keep_rows:=false) {
    retained_site:Memory_Site_Identity
    if keep_rows { retained_site=remember_memory_site(v) }
    clear_memory_reviews(&v.reviews)
    has_results:=v.ready
    if job:=v.pending; job!=nil {
        sync.atomic_store(&job.stop,true)
        thread.destroy(job.worker)
        delete(job.sites)
        e.memory_rows_destroy(&job.rows)
        e.destroy_source_guard(&job.guard)
        if job.verify_only { has_results=true } else { mem.dynamic_arena_destroy(&v.index_arena) }
        delete(job.cache_path,runtime.heap_allocator())
        free(job,runtime.heap_allocator())
    }
    tracking_discard(v.tracking.overlay)
    clear_memory_scope(v)
    if v.invalidation.selected { mem.dynamic_arena_destroy(&v.invalidation.arena) }
    if has_results {
        delete(v.evidence.confirmed); delete(v.evidence.possible)
        mem.dynamic_arena_destroy(&v.result_arena); mem.dynamic_arena_destroy(&v.index_arena)
    }
    // During reindex only, retain a numeric image without catalog pointers.
    // Project close/switch and dismissal release it after joining the worker.
    if !keep_rows { e.memory_rows_destroy(&v.rows) }
    preferences:[Overview_Section]struct { filter:Memory_List_Filter, scroll:i32, restore_scroll:bool }
    for &list,section in v.lists { preferences[section]={list.filter,list.scroll,list.restore_scroll} }
    v^={rows=v.rows,generation=v.generation+1,retained_site=retained_site,page=v.page,overview_section=v.overview_section,
        filter=v.filter,channel_filter=v.channel_filter,show_limits=v.show_limits,handoff_stage=v.handoff_stage}
    for &list,section in v.lists {
        p:=&preferences[section]
        list.filter=p.filter; list.scroll=p.scroll; list.restore_scroll=p.restore_scroll
    }
}
// Queue UI selections for the next frame. The existing review worker owns
// the index exclusively during a query (guard interning can mutate it).
request_cleanup_reset :: proc(v:^Cleanup_Review_View,index:int,only: int = -1) {
    v.reset_requested=true
    v.result={}
    v.reset=index; v.finding= -1; v.only=only
    v.section=.All if only<0 else .References
    v.counts={}; v.reset_scroll=true; v.reset_timelines={}
}

select_cleanup_reset :: proc(v:^Cleanup_Review_View,index:int,only: int = -1) {
    request_cleanup_reset(v,index,only)
    mem.dynamic_arena_free_all(&v.result_arena)
    context.allocator=mem.dynamic_arena_allocator(&v.result_arena)
    publish_cleanup_reset(v,e.cleanup_findings(&v.index,index,only))
}

publish_cleanup_reset :: proc(v:^Cleanup_Review_View,result:e.Cleanup_Findings) {
    v.reset_requested=false; v.result=result
    for item in v.result.items { v.counts[cleanup_section(item.kind)]+=1 }
    v.counts[.All]=len(v.result.items)
}
Cleanup_Section :: enum { All, Allocations, References, Later_Uses }
cleanup_section :: proc(kind:e.Cleanup_Kind) -> Cleanup_Section {
    switch kind {
    case .Allocation,.Prior_Allocation: return .Allocations
    case .At_Reset,.Caller_Binding,.External_Store,.Prior_Store: return .References
    case .Later_Read,.Caller_Read,.Unknown_Call,.Caller_Unknown_Call: return .Later_Uses
    }
    return .All
}
prepare_cleanup_review :: proc(a:^Editor,preload:=false) {
    // Cached catalogs receive their procedure bodies in place after publication.
    if !request_project_syntax(a) { return }
    index:=a.index_job
    if index!=nil && a.catalog==&index.catalog && e.guard_changed(&index.scope_guard) {
        if !index_settings_current(a,index) { return }
    }
    v:=&a.cleanup_review
    retained:=v.ready && v.catalog==a.catalog && v.tests==a.include_tests
    selecting:=retained && v.reset_requested && v.scope.build==nil && !v.check_on_use
    if retained && !selecting && (preload || !v.check_on_use) { return }
    heap:=runtime.heap_allocator()
    job:=v.pending
    if job!=nil && (job.catalog!=a.catalog || job.tests!=a.include_tests) { sync.atomic_store(&job.stop,true) }
    if job!=nil && sync.atomic_load(&job.stop) {
        if !thread.is_done(job.worker) { return }
        clear_cleanup_review(v); job=nil
    }
    if job==nil {
        context.allocator=context.temp_allocator
        cache:=editor_memory_cache_path(a)
        if retained {
            v.check_on_use=false
            if !selecting && a.local_root=="" { return }
            v.ready=false
        } else {
            clear_cleanup_review(v,keep_rows=true)
            mem.dynamic_arena_init(&v.index_arena,heap,heap)
            v.check_on_use=preload && a.local_root!=""
        }
        job=new(Cleanup_Review_Build,heap); v.pending=job
        job.previous_rows=&v.rows
        job.catalog=a.catalog; job.tests=a.include_tests; job.arena=&v.index_arena; job.verify_only=retained
        if selecting {
            mem.dynamic_arena_free_all(&v.result_arena)
            job.selecting_reset=true; job.reset=v.reset; job.only=v.only
            job.index=v.index; job.reset_arena=&v.result_arena
        }
        job.verify_sources=a.local_root!=""
        job.standalone=index==nil
        job.offer_sites=job.verify_sources && !retained && memory_sites_guarded(a)
        if job.standalone && job.verify_sources { e.begin_source_guard(&job.guard,a.root,&a.catalog.analysis_settings) }
        job.owner=a.persistence.owner
        job.read_only_cache=a.persistence.session_only
        job.cache_path=strings.clone(cache,heap)
        context.allocator=heap
        job.worker=thread.create(cleanup_review_worker,name="Memory overview")
        job.worker.data=job; thread.start(job.worker)
        return
    }
    // A visit during restore or analysis is already covered by the worker's
    // upcoming content check. Once it starts, a visit needs its own check:
    // an earlier file may have changed even while the worker is still busy.
    if !preload && v.check_on_use && !sync.atomic_load(&job.verification_started) {
        v.check_on_use=false
    }
    if !thread.is_done(job.worker) { return }
    if job.stale || !job.handoff_started && job.owner.handle!={} && !e.project_root_current(job.owner) { refresh_index(a); return }
    // Only the first poll requests fallback verification. The frame's
    // index service may consume the completed scan before the next poll.
    first_poll:=!job.handoff_started
    job.handoff_started=true
    if index!=nil && a.catalog==&index.catalog {
        if !index_snapshot_current(a,index,first_poll) { return }
    }
    thread.destroy(job.worker)
    changed:=e.guard_changed(&job.guard) || first_poll && job.guard.incomplete
    e.destroy_source_guard(&job.guard)
    // A finished preload may still be waiting for its first UI poll when
    // the user opens Memory. Give it the same check as an installed preload.
    if changed || !preload && v.check_on_use {
        if !preload { v.check_on_use=false }
        if job.standalone { e.begin_source_guard(&job.guard,a.root,&a.catalog.analysis_settings) }
        context.allocator=heap
        job.worker=thread.create(verify_cleanup_sources,name="Verify Memory sources")
        job.worker.data=job; thread.start(job.worker)
        return
    }
    v.pending=nil
    defer free(job,heap)
    defer delete(job.sites)
    defer delete(job.cache_path,heap)
    if job.selecting_reset {
        v.index.conditions=job.index.conditions
        publish_cleanup_reset(v,job.reset_result)
    }
    if job.verify_only { v.ready=true; return }
    a.persistence.memory_failed=job.cache_failed || job.verify_sources && job.cache_path==""
    e.memory_rows_destroy(&v.rows)
    v.rows=job.rows
    v.index=job.index; v.overview=job.overview; v.cache_hit=job.cache_hit
    v.map_model=job.map_model
    v.lookup=job.lookup; v.lookup.index=&v.index; v.lookup.overview=&v.overview
    mem.dynamic_arena_init(&v.result_arena,heap,heap)
    v.ready=true; v.tests=a.include_tests; v.catalog=a.catalog
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    memory_section_counts(v)
    for &list in v.lists { list.saved.item= -1; list.saved.site_reset= -1; list.saved.path_step= -1 }
    v.path_step= -1
    v.item= -1; v.site_reset= -1
    v.reset= -1
    restore_memory_site(v,job)
    if cleanup_tab_active(a) && v.page==.Resets && len(v.index.resets)>0 {
        request_cleanup_reset(v,0)
        // A restored reset page is ready only after its selection is ready.
        prepare_cleanup_review(a)
    }
}
cleanup_kind_title :: proc(kind:e.Cleanup_Kind) -> string {
    switch kind {
    case .Allocation: return "Allocation sites"
    case .Prior_Allocation: return "Possible allocations from an earlier call"
    case .At_Reset: return "References in scope at reset"
    case .Caller_Binding: return "References in scope at a caller"
    case .External_Store: return "References stored in other procedures"
    case .Prior_Store: return "References stored by an earlier call"
    case .Later_Read: return "Possible reads after reset"
    case .Caller_Read: return "Possible reads after the caller returns from cleanup"
    case .Unknown_Call: return "Passed to calls with unknown effects after reset"
    case .Caller_Unknown_Call: return "Caller arguments passed to unknown calls after cleanup"
    }
    return ""
}
cleanup_evidence_row :: proc(a:^Editor,site:e.Cleanup_Site,id:int,selected:bool,possible:=false) -> bool {
    ctx:=&a.ui; row(ctx,40); r:=ui.layout_next(ctx)
    if ui.intersection(ui.clip(ctx),r).h<=0 { return false }
    ui_id(ctx,id); defer ui.pop_id(ctx)
    control:=ui.get_id(ctx,"evidence")
    hit:=ui.button_pressed(ctx,control,r); ui.list_row_background(ctx,r,selected,ctx.focus_id==control,divider=true)
    line:=memory_site_place(a,site)
    if condition:=e.cleanup_guard_parameter(&a.cleanup_review.index,a.catalog,site); condition!="" { line=fmt.tprintf("%s   ·   if %s",line,condition) }
    else if possible { line=fmt.tprintf("%s   ·   possible",line) }
    title:=site.label
    if site.deferred { title=fmt.tprintf("%s   (deferred)",title) }
    ui.draw_control_text(ctx,fit_text(title,f32(r.w-12),16),{r.x,r.y,r.w,20},.TEXT)
    ui.draw_control_text(ctx,fit_text(line,f32(r.w-12),14),{r.x,r.y+20,r.w,20},.SECONDARY_TEXT)
    return hit
}
cleanup_reset_list :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Arena reset sites",rect) { return }; defer ui.end_window(ctx)
    ui.layout_row(ctx,[]i32{155,-1},26); ui.heading(ctx,fmt.tprintf("Arena resets (%d)",len(v.index.resets)))
    _=ui.textbox_raw(ctx,v.filter.bytes[:],&v.filter.length,ui.get_id(ctx,"Filter resets"),ui.layout_next(ctx),"Filter arena, procedure or file",leading_icon=.SEARCH)
    row(ctx,-1); ui.begin_panel(ctx,"Reset list"); defer ui.end_panel(ctx)
    matches:=0; search:=text_get(&v.filter)
    for reset,i in v.index.resets {
        entry:=&a.catalog.entries[reset.site.entry]
        if search!="" && !e.fuzzy_match(search,fmt.tprintf("%s %s %s",reset.site.label,entry.name,reset.site.source.file)) { continue }
        matches+=1
        if cleanup_evidence_row(a,reset.site,i,v.reset==i,reset.site.guard!=e.GUARD_TRUE) { request_cleanup_reset(v,i) }
    }
    if matches==0 { row(ctx); ui.text(ctx,"No matching reset sites.") }
}
cleanup_result_panel :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Cleanup results",rect) { return }; defer ui.end_window(ctx)
    memory_page_tabs(a)
    if !catalog_syntax_ready(a) { row(ctx); ui.label(ctx,"Waiting for the project index…"); return }
    if v.reset<0 { row(ctx,45); ui.text(ctx,"No recognized arena resets in the indexed project procedures."); return }
    if v.reset_requested { row(ctx); ui.text(ctx,"Tracing reset references…"); return }
    reset:=v.index.resets[v.reset]
    procedure:=&a.catalog.entries[reset.site.entry]
    row(ctx,24); ui.label(ctx,fmt.tprintf("%s   /   %s.%s",reset.site.label,procedure.package_name,procedure.name))
    memory_invalidation_button(a,reset.site)
    if reset.arena==0 { row(ctx); ui.text(ctx,"The arena expression could not be resolved."); return }
    if condition:=memory_condition_text(a,reset.site,"This reset"); condition!="" { row(ctx); ui.text(ctx,condition) }
    if verdict:=cleanup_reset_verdict(v); verdict!="" { row(ctx,22); ui.text(ctx,verdict) }
    if v.only>=0 {
        row(ctx,22); ui.label(ctx,fmt.tprintf("Following allocation   %s",v.index.allocations[v.only].site.label))
        row(ctx); if button(ctx,"Show all allocations and references") { request_cleanup_reset(v,v.reset); return }
    }
    if v.result.limited { row(ctx); ui.text(ctx,"Partial results. The call search reached its limit.") }
    if len(v.result.items)==0 { row(ctx); ui.text(ctx,"No matching allocation or reference was traced."); return }
    cleanup_section_filter(a)
    cleanup_reset_timeline(a,reset)
}
// Name the test a guarded operation depends on. The branch conditions that
// enclose it in its procedure come first. A guard on a caller's argument names
// the parameter. Anything else depends on how callers reach the procedure.
memory_condition_text :: proc(a:^Editor,site:e.Cleanup_Site,subject:string) -> string {
    if site.guard==e.GUARD_TRUE { return "" }
    test:=e.memory_field_guard(&a.cleanup_review.index,a.catalog,site)
    if test=="" { return "" }
    if test=="conditional path" { return fmt.tprintf("%s runs only on some paths into %s. No single test in that procedure decides it.",subject,a.catalog.entries[site.entry].name) }
    return fmt.tprintf("%s runs only when %s.",subject,test)
}
// One sentence on what the reset leaves behind, from the counts the filter
// tabs show. A reference that crosses the reset is only harmful if something
// reads through it afterwards, so the two counts are reported apart.
cleanup_reset_verdict :: proc(v:^Cleanup_Review_View) -> string {
    references,later,allocations:=v.counts[.References],v.counts[.Later_Uses],v.counts[.Allocations]
    retires:=memory_count(allocations,"allocation site","allocation sites")
    point:=fmt.tprintf("%s still %s into this arena after the reset",memory_count(references,"reference","references"),"points" if references==1 else "point")
    use:=fmt.tprintf("%s may use memory this reset retires",memory_count(later,"later operation","later operations"))
    switch {
    case references==0 && later==0: return fmt.tprintf("Nothing traced still points into this arena after the reset, and no later read was found. It retires %s.",retires)
    case later==0: return fmt.tprintf("%s, but no read through %s was traced afterwards.",point,"it" if references==1 else "them")
    case references==0: return fmt.tprintf("%s.",use)
    }
    return fmt.tprintf("%s, and %s.",point,use)
}
// Shared by both pages: the source of one site and links into the editor.
memory_site_evidence :: proc(a:^Editor,site:e.Cleanup_Site) {
    ctx:=&a.ui
    entry:=&a.catalog.entries[site.entry]
    v:=&a.cleanup_review
    if (v.page==.Overview || v.page==.Map) && !e.memory_scope_site(&v.scope.projection.reach,&v.index,site) {
        row(ctx); ui.label(ctx,"Outside scope · related evidence")
    }
    row(ctx); ui.label(ctx,entry.name); source_location_preview(a,site.source)
    row(ctx); ui.text(ctx,short_text(site.text,500))
    if a.cleanup_review.index.array_deletes[site.source] {
        row(ctx,44); ui.text(ctx,"An effective delete frees the array’s backing storage. Assigning nil writes to the still-live descriptor.")
    }
    visual_label:="Open type graph" if entry.kind==.Type else "Open procedure in Visual Code"
    memory_site_buttons(a,site,"Open source",visual_label)
    memory_invalidation_button(a,site)
}
cleanup_evidence_inspector :: proc(a:^Editor,w,h:f32) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Cleanup evidence",inspector_panel_rect(a,w,h),true) { return }; defer ui.end_window(ctx)
    row(ctx); ui.heading(ctx,"Source evidence")
    if !catalog_syntax_ready(a) { row(ctx); ui.text(ctx,"Waiting for the project index…"); return }
    if v.page==.Handoffs { memory_handoff_inspector(a); return }
    if v.page==.Invalidation { memory_invalidation_inspector(a); return }
    if v.page!=.Resets {
        if v.tracking.panel {
            o:=v.tracking.overlay
            if o!=nil && v.tracking.selected>=0 {
                group:=o.groups[v.tracking.selected]
                if group.match=="Matched" { source_location_preview(a,group.site.source) } else { row(ctx); ui.text(ctx,group.match) }
            }
            return
        }
        if !v.has_site { row(ctx,44); ui.text(ctx,"Select a site in the details list."); return }
        site:=v.site
        if v.path_choice.valid && v.path_step>=0 {
            path:=memory_selected_path(v,v.path_choice)
            if v.path_step<len(path.steps) {
                s:=path.steps[v.path_step]; site=s.site
                row(ctx); ui.heading(ctx,fmt.tprintf("Memory path · %d of %d",v.path_step+1,len(path.steps)))
                memory_graph_identity(a,path)
                row(ctx); ui.label(ctx,memory_step_name(s.kind))
            }
        } else if !v.path_choice.valid && v.subject.kind==.Allocation && len(v.overview.allocations[v.subject.index].outcomes)>1 {
            row(ctx,44); ui.text(ctx,"Choose an outcome under Outcomes at this site to follow its path.")
        }
        memory_site_evidence(a,site)
        tracking_site_note(a,site.source,false)
        if v.site_reset>=0 && v.site_reset<len(v.index.resets) {
            row(ctx); if button(ctx,"Review this reset") {
                request_cleanup_reset(v,v.site_reset,v.subject.index if v.subject.kind==.Allocation else -1); v.page=.Resets
            }
        }
        memory_outcome_table(a)
        return
    }
    if v.reset<0 || v.reset>=len(v.index.resets) { row(ctx); ui.text(ctx,"Select an arena reset."); return }
    site:=v.index.resets[v.reset].site
    if v.finding>=0 && v.finding<len(v.result.items) { site=v.result.items[v.finding].site }
    memory_site_evidence(a,site)
    if site.entry!=v.index.resets[v.reset].site.entry {
        row(ctx); ui.text(ctx,"Candidate in another procedure. Call order and receiver instance depend on the run.")
    }
    if v.finding>=0 {
        finding:=v.result.items[v.finding]
        if finding.allocation>=0 && finding.allocation!=v.only {
            row(ctx); if button(ctx,"Follow this allocation") { request_cleanup_reset(v,v.reset,finding.allocation) }
        }
        row(ctx); if button(ctx,"Inspect reset statement") { v.finding= -1 }
    }
}

memory_page_tabs :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review
    pages:=[5]Memory_Page{.Map,.Overview,.Handoffs,.Resets,.Invalidation}
    labels:=[5]string{"Map","Overview","Handoffs",fmt.tprintf("Arena resets (%d)",len(v.index.resets)),"Invalidation"}
    active,_:=slice.linear_search(pages[:],v.page)
    choice:=bordered_tab_strip(ctx,"Memory pages",labels[:],active,32)
    if choice<0 || pages[choice]==v.page { return }
    v.page=pages[choice]
    if v.page==.Map { memory_map_pick(a,v.map_pick) }
    if v.page==.Resets && v.reset<0 && len(v.index.resets)>0 { request_cleanup_reset(v,0) }
}
memory_site_place :: proc(a:^Editor,site:e.Cleanup_Site,mark_outside_scope:=true) -> string {
    context.allocator=context.temp_allocator
    item:=&a.catalog.entries[site.entry]
    place:=fmt.tprintf("%s.%s   ·   %s:%d",item.package_name,item.name,filepath.base(site.source.file),site.source.line)
    v:=&a.cleanup_review
    if mark_outside_scope && (v.page==.Overview || v.page==.Map) && !e.memory_scope_site(&v.scope.projection.reach,&v.index,site) {
        place=fmt.tprintf("Outside scope · %s",place)
    }
    visit:=e.memory_iteration_title(&a.cleanup_review.index,site)
    if visit!="" { return fmt.tprintf("%s   ·   %s",place,visit) }
    return place
}
memory_overview_row :: proc(a:^Editor,title,detail:string,id:int,selected:bool) -> bool {
    ctx:=&a.ui; row(ctx,40); r:=ui.layout_next(ctx)
    if ui.intersection(ui.clip(ctx),r).h<=0 { return false }
    return memory_overview_row_at(ctx,r,title,detail,id,selected)
}
memory_overview_row_at :: proc(ctx:^ui.Context,r:ui.Rect,title,detail:string,id:int,selected:bool) -> bool {
    ui_id(ctx,id); defer ui.pop_id(ctx)
    control:=ui.get_id(ctx,"overview row")
    hit:=ui.button_pressed(ctx,control,r); ui.list_row_background(ctx,r,selected,ctx.focus_id==control,divider=true)
    ui.draw_control_text(ctx,fit_text(title,f32(r.w-12),16),{r.x,r.y,r.w,20},.TEXT)
    ui.draw_control_text(ctx,fit_text(detail,f32(r.w-12),14),{r.x,r.y+20,r.w,20},.SECONDARY_TEXT)
    return hit
}
// Notes explain allocator behavior and the allocation contract of a procedure.
memory_warning_section :: proc(kind:e.Memory_Warning_Kind) -> Overview_Section { return .Notes if kind==.Context_Result || kind==.Arena_Release || kind==.Possible_Release else .Warnings }
memory_warning_route :: proc(o:^e.Memory_Overview,w:e.Memory_Warning)->e.Allocator_Release_Route {
    i:=w.reset_subject.index
    if w.reset_subject.kind==.Release && i>=0 && i<len(o.release_routes) { return o.release_routes[i] }
    return .Normal
}
memory_warning_title :: proc(o:^e.Memory_Overview,w:e.Memory_Warning) -> string {
    switch w.kind {
    case .Boundary_Cleanup:
        if w.possible { return fmt.tprintf("%s may release storage owned by external code",w.site.label) }
        return fmt.tprintf("%s attempts to release storage owned by external code",w.site.label)
    case .Async_Lifetime: return fmt.tprintf("%s · %s",e.memory_async_state_label(o.async_lifetimes[w.async_row].state),w.site.label)
    case .Use_After_Free:
        if w.borrow_row>0 { return fmt.tprintf("%s%s · %s","Possible: " if w.possible && !w.backing_move else "",e.memory_borrow_label(o.borrows[w.borrow_row-1].state),w.site.label) }
        if w.backing_move { return fmt.tprintf("%s may access backing storage that moved",w.site.label) }
        if w.prior_iteration { return fmt.tprintf("%s may use storage freed on a preceding iteration",w.site.label) }
        if w.possible && len(w.ordered_steps)>0 { return fmt.tprintf("%s may use storage released on this call path",w.site.label) }
        if w.possible && w.backing_access { return fmt.tprintf("%s may access released array storage",w.site.label) }
        if w.possible { return fmt.tprintf("%s may be used after a conditional release",w.site.label) }
        return fmt.tprintf("%s is used after it is released",w.site.label)
    case .Double_Free:
        if w.prior_iteration { return fmt.tprintf("%s may be released again on a later iteration",w.site.label) }
        if w.possible { return fmt.tprintf("%s may be released twice",w.site.label) }
        return fmt.tprintf("%s is released twice",w.site.label)
    case .Allocator_Mismatch:
        switch memory_warning_route(o,w) {
        case .Wrong_Handle: return fmt.tprintf("Tracker did not register %s",w.site.label)
        case .Bypassed: return fmt.tprintf("Free of %s bypasses its tracker",w.site.label)
        case .Forgotten: return fmt.tprintf("Tracker no longer records %s",w.site.label)
        case .Possibly_Forgotten: return fmt.tprintf("Tracker may have forgotten %s",w.site.label)
        case .Resize_Uncertain: return fmt.tprintf("Free of %s depends on which address the resize returned",w.site.label)
        case .Normal,.Resize_Result:
        }
        if w.allocator<0 { return fmt.tprintf("Free of %s uses a different allocator from its allocation",w.site.label) }
        return fmt.tprintf("Free of %s uses a different allocator from %s, which allocated it",w.site.label,memory_allocator_name(o,w.allocator))
    case .Temp_Escape: return fmt.tprintf("Temp memory stored in %s",o.owners[w.owner].label)
    case .Arena_Release:
        if w.allocator>=0 && o.allocators[w.allocator].caps[.Free]==.No_Effect { return fmt.tprintf("Free of %s returns without retiring storage",w.site.label) }
        return fmt.tprintf("Individual free of %s is unsupported by %s",w.site.label,memory_allocator_name(o,w.allocator))
    case .Possible_Release: return fmt.tprintf("Individual free of %s depends on the allocator or allocation order",w.site.label)
    case .Unreleased:
        if w.possible { return fmt.tprintf("No release traced for %s with %s",w.site.label,memory_allocator_name(o,w.allocator)) }
        if w.has_related { return fmt.tprintf("%s   ·   no release traced for %s",w.site.label,w.related.label) }
        return fmt.tprintf("No release traced for %s",w.site.label)
    case .No_Release:
        owner:=&o.owners[w.owner]
        if owner.status==.Partial_Release || owner.status==.Temp_Escape { return fmt.tprintf("Some memory stored in %s has no release",owner.label) }
        return fmt.tprintf("No release found for %s",owner.label)
    case .Context_Result: return fmt.tprintf("%s returns allocated memory without an allocator parameter",w.site.label)
    }
    return ""
}
memory_short_place :: proc(site:e.Cleanup_Site) -> string {
    return fmt.tprintf("%s:%d",filepath.base(site.source.file),site.source.line)
}
// What goes wrong if the finding holds, in terms of this code: which
// operation retires the memory, and which access or release comes after it.
// Kinds whose details already explain their contract return "".
memory_warning_consequence :: proc(a:^Editor,w:e.Memory_Warning) -> string {
    v:=&a.cleanup_review; o:=&v.overview; idx:=&v.index
    earlier:=" on an earlier loop iteration" if w.prior_iteration else " earlier on this call path" if len(w.ordered_steps)>0 else ""
    switch w.kind {
    case .Temp_Escape:
        owner:=o.owners[w.owner].label
        evidence:=memory_subject_evidence(a,w.reset_subject,w.allocator)
        resets:=evidence.confirmed[:] if len(evidence.confirmed)>0 else evidence.possible[:]
        if len(resets)==0 { return fmt.tprintf("%s keeps a pointer into temp memory. The next reset of that allocator retires the memory, and %s then points to freed storage.",owner,owner) }
        reset:=idx.resets[resets[0]].site
        when_:=fmt.tprintf(" when %s returns",a.catalog.entries[reset.entry].name) if reset.deferred else ""
        verb:="retires" if len(evidence.confirmed)>0 else "can retire"
        deferred:="The deferred " if reset.deferred else ""
        return fmt.tprintf("%s keeps a pointer into temp memory. %s%s at %s %s it%s, and %s then points to freed storage.",
            owner,deferred,reset.text,memory_short_place(reset),verb,when_,owner)
    case .Use_After_Free:
        if w.borrow_row>0 || !w.has_related { return "" }
        if w.backing_move { return fmt.tprintf("If %s at %s moves the buffer, %s at %s still uses the old address.",w.related.text,memory_short_place(w.related),w.site.text,memory_short_place(w.site)) }
        verb:="may have released" if w.possible else "has already released"
        return fmt.tprintf("%s at %s reads memory that %s at %s %s%s. Reading freed memory can return stale data or crash.",
            w.site.text,memory_short_place(w.site),w.related.text,memory_short_place(w.related),verb,earlier)
    case .Double_Free:
        if !w.has_related { return "" }
        verb:="may have released" if w.possible else "has already released"
        return fmt.tprintf("%s at %s frees memory that %s at %s %s%s. Freeing it twice can corrupt the allocator.",
            w.site.text,memory_short_place(w.site),w.related.text,memory_short_place(w.related),verb,earlier)
    case .Allocator_Mismatch:
        route:=memory_warning_route(o,w)
        if route!=.Normal && route!=.Resize_Result { return "" }
        return fmt.tprintf("%s at %s gives the memory to an allocator that does not own it. The free can fail, damage that allocator, or leave the memory allocated.",w.site.text,memory_short_place(w.site))
    case .Unreleased:
        if w.allocation<0 { return "" }
        site:=idx.allocations[w.allocation].site
        return fmt.tprintf("%s at %s is not freed on this path, so it stays allocated in %s until the program exits or that allocator is destroyed.",site.text,memory_short_place(site),memory_allocator_name(o,w.allocator))
    case .No_Release:
        owner:=o.owners[w.owner].label
        return fmt.tprintf("No delete or free was found for the memory stored in %s, so it stays allocated until the program exits.",owner)
    case .Async_Lifetime,.Boundary_Cleanup,.Arena_Release,.Possible_Release,.Context_Result:
    }
    return ""
}
memory_allocator_name :: proc(o:^e.Memory_Overview,index:int) -> string {
    if index<0 || index>=len(o.allocators) { return "its allocator" }
    return e.memory_allocator_display(o.allocators[index])
}
memory_fate_title :: proc(fate:e.Memory_Fate) -> string {
    switch fate {
    case .Temp: return "Temp-managed"
    case .Arena: return "Arena-managed"
    case .Released: return "Released"
    case .Possibly_Released: return "Possibly released"
    case .Stored: return "Stored in a field or global"
    case .Transferred: return "Cleanup transferred to external code"
    case .Handed_Off: return "Passed to code outside the analysis"
    case .Unreleased: return "No release traced"
    case .Mixed: return "Different outcomes across paths"
    case .Unresolved: return "Unresolved"
    }
    return ""
}
memory_detail_part :: proc(b:^strings.Builder,text:string) {
    if strings.builder_len(b^)>0 { strings.write_string(b,"   ·   ") }
    strings.write_string(b,text)
}
memory_procedure_detail :: proc(a:^Editor,p:e.Memory_Procedure) -> string {
    o:=&a.cleanup_review.overview
    b:=strings.builder_make(context.temp_allocator)
    if len(p.allocations)>0 {
        fates:[e.Memory_Fate]int
        for i in p.allocations { fates[o.allocations[i].fate]+=1 }
        text:=memory_count(len(p.allocations),"allocation","allocations")
        if p.site_count>0 && p.site_count!=len(p.allocations) { text=fmt.tprintf("%d analyzed instances at %s",len(p.allocations),memory_count(p.site_count,"site","sites")) }
        if fates[.Unreleased]>0 { text=fmt.tprintf("%s (%d without a traced release)",text,fates[.Unreleased]) }
        if fates[.Mixed]>0 { text=fmt.tprintf("%s (%d with mixed outcomes)",text,fates[.Mixed]) }
        memory_detail_part(&b,text)
    }
    if len(p.indirect)>0 { memory_detail_part(&b,memory_count(len(p.indirect),"indirect call","indirect calls")) }
    if len(p.call_results)>0 { memory_detail_part(&b,memory_count(len(p.call_results),"call outcome","call outcomes")) }
    if len(p.releases)>0 { memory_detail_part(&b,memory_count(len(p.releases),"release","releases")) }
    if len(p.possible_releases)>0 { memory_detail_part(&b,memory_count(len(p.possible_releases),"possible release","possible releases")) }
    if len(p.frees)>0 { memory_detail_part(&b,fmt.tprintf("frees %s",strings.join(p.frees[:],", ",context.temp_allocator))) }
    if p.returns_memory { memory_detail_part(&b,"returns allocated memory") }
    if p.takes_allocator { memory_detail_part(&b,"takes an allocator") }
    if p.uses_temp { memory_detail_part(&b,"uses temp memory") }
    return strings.to_string(b)
}
memory_owner_status :: proc(status:e.Memory_Owner_Status) -> string {
    switch status {
    case .Temp_Escape: return "Holds temp memory, valid only until the next temp reset"
    case .No_Release: return "No release found for the stored context allocator memory"
    case .Partial_Release: return "Release found for only some of the stored memory"
    case .Released: return "Released with delete or free"
    case .Possibly_Released: return "Individual release depends on a condition, the allocator, or allocation order"
    case .Arena: return "Lives in an arena"
    case .Caller: return "Stored with a caller-supplied allocator"
    }
    return ""
}
memory_allocator_title :: proc(a:e.Memory_Allocator) -> string {
    if a.interface!=nil { return e.memory_allocator_display(a) }
    switch a.kind {
    case .Temp: return fmt.tprintf("%s   (thread-local temp arena)",a.label)
    case .External: return a.label
    case .Context: return "context.allocator   (heap unless a caller overrides it)"
    case .Arena: return fmt.tprintf("%s   (arena)",e.memory_allocator_display(a))
    case .Caller: return a.label
    }
    return a.label
}
memory_count :: proc(n:int,one,many:string) -> string { return fmt.tprintf("%d %s",n,one if n==1 else many) }
memory_allocator_counts :: proc(x:e.Memory_Allocator) -> string {
    count:=memory_count(len(x.allocations),"allocation site","allocation sites")
    if x.site_count>0 && x.site_count!=len(x.allocations) { count=fmt.tprintf("%d analyzed instances at %s",len(x.allocations),memory_count(x.site_count,"site","sites")) }
    return fmt.tprintf("%s   ·   %s   ·   %s into fields or globals   ·   %s",
        count,memory_count(len(x.resets),"reset","resets"),
        memory_count(len(x.stores),"store","stores"),memory_count(len(x.releases),"release","releases"))
}
memory_owner_detail :: proc(o:^e.Memory_Overview,owner:e.Memory_Owner) -> string {
    b:=strings.builder_make(context.temp_allocator)
    strings.write_string(&b,memory_owner_status(owner.status))
    if owner.status==.Temp_Escape && owner.has_context { memory_detail_part(&b,memory_owner_status(owner.context_status)) }
    for ai,i in owner.allocators {
        strings.write_string(&b,"   ·   " if i==0 else ", ")
        strings.write_string(&b,e.memory_allocator_display(o.allocators[ai]))
    }
    return strings.to_string(b)
}
memory_overview_select :: proc(v:^Cleanup_Review_View,item:int) {
    v.path_choice={}; v.path_step= -1
    v.type_field=0; v.type_write=0; v.item=item; v.has_site=false; v.site_reset= -1; v.item_scroll=true; v.subject={}
}
memory_overview_panel :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if v.overview_section<min(Overview_Section) || v.overview_section>max(Overview_Section) { v.overview_section=.Warnings }
    if !panel(ctx,"Memory overview",rect) { return }; defer ui.end_window(ctx)
    memory_page_tabs(a)
    if !catalog_syntax_ready(a) { row(ctx); ui.label(ctx,"Waiting for the project index…"); return }
    if memory_scope_controls(a,actions=true) { return }
    scope:=a.catalog.analysis_settings.exclusions
    if scope.tests || len(scope.paths)>0 {
        row(ctx,20)
        label:="Test files excluded" if scope.tests else ""
        if len(scope.paths)>0 {
            label=fmt.tprintf("%d excluded path%s%s",len(scope.paths),"" if len(scope.paths)==1 else "s"," · Test files excluded" if scope.tests else "")
        }
        ui.caption(ctx,label)
    }
    labels:=memory_section_labels(v)
    // In a narrow panel the tabs alone would fill the space the rows need.
    if bordered_tab_rows(ctx,labels,ui.get_layout(ctx).body.w)>2 {
        _=memory_filter_choice(a,v.overview_section,.Section,int(v.overview_section))
    } else if choice:=bordered_tab_strip(ctx,"Overview sections",labels,int(v.overview_section),29); choice>=0 {
        memory_open_section(v,Overview_Section(choice))
    }
    if tracking_overview(a) { return }
    if memory_report_controls(a) { return }
    memory_list_limits(a)
    memory_filter_panel(a,v.section_counts[v.overview_section])
}
memory_section_labels :: proc(v:^Cleanup_Review_View) -> []string {
    names:=[Overview_Section]string{.Warnings="Warnings",.Allocators="Allocators",.Owners="Owners",.Procedures="Procedures",.Notes="Notes",.Borrows="Borrows",.Types="Types"}
    labels:=make([]string,len(Overview_Section),context.temp_allocator)
    for name,section in names { labels[int(section)]=fmt.tprintf("%s (%d)",name,v.section_counts[section]) }
    return labels
}
memory_open_section :: proc(v:^Cleanup_Review_View,section:Overview_Section) {
    v.tracking.panel=false
    memory_switch_list(v,section)
}
// One group of sites in the details list. resets, when given, holds the
// reset index of each site so the inspector can open it on the Resets page.
memory_detail_group :: proc(a:^Editor,heading:string,sites:[]e.Cleanup_Site,id_base:int,resets:[]int=nil,kind:=e.Memory_Reset_Subject_Kind.None,indices:[]int=nil,titles:[]string=nil,choices:[]Memory_Path_Choice=nil,path_steps:=false) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if len(sites)==0 { return }
    row(ctx,25); ui.heading(ctx,fmt.tprintf("%s (%d)",heading,len(sites)))
    for site,i in sites {
        selected:=v.has_site && v.site.entry==site.entry && v.site.source==site.source && v.site.order==site.order && v.site.label==site.label
        if choices!=nil && choices[i].valid { selected=selected && v.path_choice==choices[i] }
        if path_steps && v.path_step>=0 { selected=selected && v.path_step==i }
        row_site:=site
        if titles!=nil { row_site.label=titles[i] }
        if cleanup_evidence_row(a,row_site,id_base+i,selected) {
            v.path_choice={}; v.path_step=i if path_steps else -1
            if choices!=nil { v.path_choice=choices[i] }
            else if kind==.Store {
                allocator:=v.item if v.overview_section==.Allocators else -1
                v.path_choice={true,{.Store,indices[i],allocator}}
            } else if resets==nil && (v.overview_section==.Warnings || v.overview_section==.Notes) {
                v.path_choice={true,{.Warning,v.item,0}}
            }
            v.site=site; v.has_site=true; v.site_reset=resets[i] if resets!=nil else -1
            if resets==nil { v.subject={kind,indices[i]} if kind!=.None else {} }
        }
    }
}
memory_borrow_group :: proc(a:^Editor,i:int) {
    b:=a.cleanup_review.overview.borrows[i]
    if detail:=e.memory_borrow_detail(b); detail!="" { row(&a.ui,42); ui.text(&a.ui,detail) }
    if step,ok:=e.borrow_invalidator(b); ok { memory_invalidation_button(a,step.site) }
    sites:=make([]e.Cleanup_Site,len(b.steps),context.temp_allocator)
    titles:=make([]string,len(b.steps),context.temp_allocator)
    choices:=make([]Memory_Path_Choice,len(b.steps),context.temp_allocator)
    for step,j in b.steps {
        sites[j]=step.site; titles[j]=fmt.tprintf("%s · %s",memory_step_name(step.kind),step.site.text)
        choices[j]={true,{.Borrow,i,0}}
    }
    memory_detail_group(a,e.memory_borrow_label(b.state),sites,1000,titles=titles,choices=choices,path_steps=true)
}
memory_async_group :: proc(a:^Editor,rows:[]int) {
    sites:=make([dynamic]e.Cleanup_Site,context.temp_allocator)
    titles:=make([dynamic]string,context.temp_allocator)
    paths:=make([dynamic]Memory_Path_Choice,context.temp_allocator)
    for i in rows {
        item:=a.cleanup_review.overview.async_lifetimes[i]
        target:=a.catalog.entries[item.target].name if item.target>=0 else "unresolved target"
        detail:=fmt.tprintf("%s · %s",e.memory_async_state_label(item.state),target)
        if item.subject!="" { detail=fmt.tprintf("%s · %s",detail,item.subject) }
        if item.member!="" { detail=fmt.tprintf("%s · field %s",detail,item.member) }
        if item.caller!=0 {
            site:=a.cleanup_review.index.call_sites[item.caller]
            detail=fmt.tprintf("%s · %s line %d, column %d",detail,a.catalog.entries[site.entry].name,site.source.line,site.source.column)
        }
        if visit:=e.memory_iteration_title(&a.cleanup_review.index,item.handoff); visit!="" { detail=fmt.tprintf("%s · %s",detail,visit) }
        if item.limited { detail=fmt.tprintf("%s · partial search",detail) }
        append(&sites,item.handoff); append(&titles,detail); append(&paths,Memory_Path_Choice{true,{.Async,i,0}})
    }
    memory_detail_group(a,"Asynchronous lifetimes",sites[:],9700000,titles=titles[:],choices=paths[:])
}

memory_indirect_group :: proc(a:^Editor,records:[]int) {
    idx:=&a.cleanup_review.index
    sites:=make([dynamic]e.Cleanup_Site,context.temp_allocator)
    titles:=make([dynamic]string,context.temp_allocator)
    for i in records {
        record:=idx.indirect[i]
        site:=idx.call_sites[record.call]
        project:=idx.call_targets[record.call]
        for group,j in ([3][]int{project[:],record.external_targets[:],record.supplied_targets[:]}) {
            for target in group {
                decl:=a.catalog.entries[target]
                append(&sites,e.Cleanup_Site{entry=target,source=decl.source,text=decl.signature,label=decl.name})
                role:="supplied callback" if j==2 else "external target" if j==1 else "target"
                append(&titles,fmt.tprintf("%s · %s %s.%s",site.label,role,decl.package_name,decl.name))
            }
        }
        if record.reason!=.Resolved {
            append(&sites,site); append(&titles,fmt.tprintf("%s · %s",site.label,e.memory_call_reason(record.reason)))
        }
    }
    memory_detail_group(a,"Indirect calls",sites[:],9500000,titles=titles[:])
}

memory_ownership_group :: proc(a:^Editor,entry:= -1,slot:=0) {
    idx:=&a.cleanup_review.index
    sites:=make([dynamic]e.Cleanup_Site,context.temp_allocator)
    titles:=make([dynamic]string,context.temp_allocator)
    choices:=make([dynamic]Memory_Path_Choice,context.temp_allocator)
    rows:=idx.ownership_by_entry[entry] if entry>=0 else idx.ownership_by_slot[slot]
    for i in rows {
        item:=idx.ownership[i]
        append(&sites,item.site)
        append(&titles,fmt.tprintf("%v · %s (%s)",item.state,item.field,item.flag))
        append(&choices,Memory_Path_Choice{true,{.Ownership,i,0}})
    }
    memory_detail_group(a,"Field ownership",sites[:],9000000,titles=titles[:],choices=choices[:])
}

memory_access_sites :: proc(accesses:[]e.Cleanup_Access,list:[]int) -> []e.Cleanup_Site {
    sites:=make([]e.Cleanup_Site,len(list),context.temp_allocator)
    for i,k in list { sites[k]=accesses[i].site }
    return sites
}
memory_release_sites :: proc(releases:[]e.Cleanup_Release,list:[]int) -> []e.Cleanup_Site {
    sites:=make([]e.Cleanup_Site,len(list),context.temp_allocator)
    for i,k in list { sites[k]=releases[i].site; sites[k].guard=releases[i].guard }
    return sites
}
// Allocation sites grouped by where their memory ends up.
memory_call_group :: proc(a:^Editor,heading:string,calls:[]e.Memory_Call_Result,id_base:int) {
    if len(calls)==0 { return }
    idx:=&a.cleanup_review.index; sites:=make([]e.Cleanup_Site,len(calls),context.temp_allocator)
    titles:=make([]string,len(calls),context.temp_allocator)
    choices:=make([]Memory_Path_Choice,len(calls),context.temp_allocator)
    occurrences:=make(map[[2]int]int,context.temp_allocator)
    for item in calls { occurrences[{item.allocation,item.outcome.call}]+=1 }
    for item,j in calls {
        sites[j]=e.memory_outcome_site(idx,item.allocation,item.outcome)
        choices[j]={true,{.Outcome,item.allocation,item.outcome_index}}
        origin:=idx.allocations[item.allocation].site
        titles[j]=fmt.tprintf("%s   ·   %s in %s",sites[j].label,origin.label,a.catalog.entries[origin.entry].name)
        if item.outcome.call==0 || occurrences[{item.allocation,item.outcome.call}]>1 {
            titles[j]=fmt.tprintf("%s · %s",titles[j],memory_allocator_name(&a.cleanup_review.overview,item.outcome.allocator))
        }
    }
    memory_detail_group(a,heading,sites,id_base,titles=titles,choices=choices)
}
memory_allocations_by_fate :: proc(a:^Editor,list:[]int,id_base:int,allocator: int = -1,skip:bit_set[e.Memory_Fate]={}) {
    o:=&a.cleanup_review.overview; idx:=&a.cleanup_review.index
    for fate in e.Memory_Fate {
        if fate in skip { continue }
        sites:[dynamic]e.Cleanup_Site; sites.allocator=context.temp_allocator
        titles:=make([dynamic]string,context.temp_allocator)
        calls:=make([dynamic]e.Memory_Call_Result,context.temp_allocator)
        ids:=make([dynamic]int,context.temp_allocator)
        choices:=make([dynamic]Memory_Path_Choice,context.temp_allocator)
        for i in list {
            allocation:=&o.allocations[i]; shown:=false; last_allocator:= -1
            for x,j in allocation.outcomes {
                if x.fate!=fate || allocator>=0 && x.allocator!=allocator { continue }
                if !shown {
                    site:=idx.allocations[i].site
                    append(&sites,site); append(&ids,i); append(&titles,fmt.tprintf("%s   ·   partial call ordering",site.label) if allocation.order_limited else site.label); shown=true
                    append(&choices,Memory_Path_Choice{true,{.Outcome,i,j}})
                } else { choices[len(choices)-1]={} }
                if allocator<0 && x.allocator>=0 && last_allocator!=x.allocator && o.allocators[x.allocator].kind==.Caller {
                    label:=o.allocators[x.allocator].label
                    titles[len(titles)-1]=fmt.tprintf("%s   ·   %s",titles[len(titles)-1],label)
                }
                last_allocator=x.allocator
                if len(allocation.outcomes)>1 { append(&calls,e.Memory_Call_Result{i,x,j}) }
            }
        }
        memory_detail_group(a,fmt.tprintf("Allocations: %s",memory_fate_title(fate)),sites[:],id_base+int(fate)*100000,kind=.Allocation,indices=ids[:],titles=titles[:],choices=choices[:])
        memory_call_group(a,fmt.tprintf("Calls: %s",memory_fate_title(fate)),calls[:],4000000+id_base+int(fate)*100000)
    }
}
memory_reset_sites :: proc(a:^Editor,heading:string,list:[]int,id_base:int) {
    v:=&a.cleanup_review
    sites:=make([]e.Cleanup_Site,len(list),context.temp_allocator)
    for i,k in list { sites[k]=v.index.resets[i].site }
    memory_detail_group(a,heading,sites,id_base,list)
}
// The resets that can retire a subject, computed once per selection.
memory_subject_evidence :: proc(a:^Editor,subject:e.Memory_Reset_Subject,allocator: int = -1) -> ^e.Memory_Reset_Evidence {
    v:=&a.cleanup_review
    if v.cached_subject!=subject || v.cached_allocator!=allocator {
        delete(v.evidence.confirmed); delete(v.evidence.possible)
        context.allocator=runtime.heap_allocator()
        v.evidence=e.memory_reset_evidence(&v.index,&v.overview,subject,allocator)
        v.cached_subject=subject; v.cached_allocator=allocator
    }
    return &v.evidence
}
memory_subject_resets :: proc(a:^Editor,subject:e.Memory_Reset_Subject,allocator: int = -1) {
    v:=&a.cleanup_review
    // Keep the review link on the same caller and allocator as the selected path.
    if v.path_choice.valid && v.path_choice.selection.kind==.Outcome {
        lifetime:=memory_selected_path(v,v.path_choice).lifetime
        if lifetime.state!=.None {
            if lifetime.state==.Incomplete { row(&a.ui); ui.text(&a.ui,memory_lifetime_detail(a,lifetime)) }
            if lifetime.reset>0 {
                heading:="Possible resets" if lifetime.state==.Conditional else "Matching resets"
                memory_reset_sites(a,heading,[]int{lifetime.reset-1},2000000)
            }
            return
        }
    }
    if subject.kind==.None { return }
    memory_subject_evidence(a,subject,allocator)
    memory_reset_sites(a,"Matching resets",v.evidence.confirmed[:],2000000)
    memory_reset_sites(a,"Possible resets",v.evidence.possible[:],3000000)
    if v.evidence.limited { row(&a.ui); ui.text(&a.ui,"Partial reset evidence. The search reached its limit.") }
    else if len(v.evidence.confirmed)+len(v.evidence.possible)==0 { row(&a.ui); ui.text(&a.ui,"No matching reset was traced.") }
}
memory_allocator_contract :: proc(a:^Editor,selected:int) {
    o:=&a.cleanup_review.overview; idx:=&a.cleanup_review.index; ctx:=&a.ui
    g:=&o.allocators[selected]
    funding :: proc(a:^Editor,i:int)->string {
        o:=&a.cleanup_review.overview
        if i<0 { return "unknown" }
        if o.allocators[i].interface==nil && o.allocators[i].kind==.Context { return "heap / context.allocator" }
        return e.memory_allocator_display(o.allocators[i])
    }
    if g.interface!=nil {
        row(ctx); ui.text(ctx,fmt.tprintf("Backing allocator · %s",funding(a,g.backing_allocator)))
        if len(g.interface.parents)>1 || len(g.interface.metadata)>1 {
            for source,i in o.allocators {
                if len(g.interface.parents)>1 && slice.contains(g.interface.parents[:],source.identity) {
                    row(ctx); ui.text(ctx,fmt.tprintf("Possible payload backing · %s",funding(a,i)))
                }
                if len(g.interface.metadata)>1 && slice.contains(g.interface.metadata[:],source.identity) {
                    row(ctx); ui.text(ctx,fmt.tprintf("Possible bookkeeping allocator · %s",funding(a,i)))
                }
            }
        }
        owner:=g.backing_allocator
        for depth:=0;owner>=0 && o.allocators[owner].interface!=nil && depth<32;depth+=1 { owner=o.allocators[owner].backing_allocator }
        row(ctx); ui.text(ctx,fmt.tprintf("Payload storage owner · %s",funding(a,owner)))
        if g.interface.kind==.Tracking {
            row(ctx); ui.text(ctx,fmt.tprintf("Bookkeeping allocator · %s",funding(a,g.internals_allocator)))
            row(ctx,40); ui.text(ctx,"The effective operations below follow the backing procedure. Query_Features can advertise operations the backing allocator rejects.")
            row(ctx,40); ui.text(ctx,"A free needs an entry in this tracker and each backing tracker. A successful bulk reset retires backing storage. The tracker clears its entries only when clear_on_free_all is true.")
        }
        if g.interface.implementation>=0 {
            entry:=a.catalog.entries[g.interface.implementation]
            row(ctx); ui.text(ctx,fmt.tprintf("Allocator procedure · %s",entry.name))
        }
        if g.interface.kind==.Opaque || g.interface.mixed {
            row(ctx,40); ui.text(ctx,"The implementation or backing varies at runtime. Operations without a source-supported result have unknown effects.")
        }
    } else if g.kind!=.Caller {
        funds_tracker:=false
        for b in o.bookkeeping { if b.funding==selected { funds_tracker=true; break } }
        if !funds_tracker { return }
    }
    for op in e.Allocator_Op {
        row(ctx); ui.text(ctx,fmt.tprintf("%v · %s",op,e.allocator_capability_text(g.caps[op])))
    }
    row(ctx,42); ui.text(ctx,"Resize to zero uses Free. A successful resize can move the buffer. When Resize is unsupported the runtime can allocate, copy and attempt to free the old buffer.")
    attempts:=idx.failed_allocator_requests[g.identity]
    memory_detail_group(a,"Allocation attempts that cannot create storage",attempts[:],8750000)
    for resize,i in idx.allocator_resizes {
        if e.allocator_identity(idx,resize.allocator)!=g.identity { continue }
        heading:="Resize may move storage on success"
        if resize.zero { heading="Resize to zero dispatches Free" }
        else if resize.fresh { heading="Resize from nil requests fresh storage" }
        else if resize.in_place { heading="Equal size and alignment preserve the address" }
        else if resize.retains_old { heading="Growth can return a new address. The arena retains the original bytes until reset." }
        else if g.caps[resize.op]==.Unsupported { heading="Unsupported resize falls back to allocate, copy and free" }
        else if g.caps[resize.op]==.Unknown { heading="Resize effect unknown" }
        memory_detail_group(a,heading,[]e.Cleanup_Site{resize.site},8700000+i)
    }
    for meta,i in o.bookkeeping {
        if meta.wrapper!=selected && meta.funding!=selected { continue }
        row(ctx); ui.text(ctx,fmt.tprintf("%s.%s · capacity funded by %s",o.allocators[meta.wrapper].label,meta.field,funding(a,meta.funding)))
        row(ctx); ui.text(ctx,fmt.tprintf("Freeing this capacity on tracker destruction · %s",e.allocator_capability_text(meta.destroy_effect)))
        memory_detail_group(a,"Operations that may grow capacity",meta.growth[:],8100000+4000*i)
        memory_detail_group(a,"Tracker destruction",meta.destroy[:],8102000+4000*i)
        memory_reset_sites(a,"Backing resets that can retire this capacity",meta.resets[:],8800000+4000*i)
    }
    if g.interface!=nil {
        for event,i in idx.allocator_events {
            if event.handle!=g.identity { continue }
            heading:=""
            switch event.kind {
            case .Init: heading="Tracker configuration"
            case .Clear,.Reset_Records: heading="Clears records and retains capacity"
            case .Bulk: heading="Bulk reset attempt"
            case .Record_Bad_Free,.Other_Callback: heading="Bad-free callback configuration"
            case .Clear_Flag: heading="Bulk-reset bookkeeping configuration"
            case .Destroy: continue
            }
            memory_detail_group(a,heading,[]e.Cleanup_Site{event.site},8600000+i)
        }
    }
}
// With a selected evidence path, the lifecycle diagram sits beside the site
// list when there is room, so the clicked row keeps its position; otherwise
// it sits above the list.
memory_details_panel :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Memory details",rect) { return }; defer ui.end_window(ctx)
    sites:=ui.get_container(ctx,"Detail sites")
    reset_scroll:=v.item_scroll
    if v.item_scroll { sites.scroll={}; v.item_scroll=false }
    path,shown:=memory_lifecycle_path(a)
    if shown && rect.width>=LIFECYCLE_SIDE_MIN_WIDTH {
        v.lifecycle_offset=0
        ui.layout_row(ctx,[]i32{max(380,i32(rect.width*0.4)),-1},-1)
        memory_detail_sites(a)
        ui.begin_panel(ctx,"Lifecycle view"); memory_lifecycle_band(a,path); ui.end_panel(ctx)
        return
    }
    band:=memory_lifecycle_band(a,path,i32(rect.height)) if shown else 0
    if !reset_scroll && band!=v.lifecycle_offset { sites.scroll.y=max(0,sites.scroll.y+band-v.lifecycle_offset) }
    v.lifecycle_offset=band
    row(ctx,-1); memory_detail_sites(a)
}
memory_detail_sites :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; o:=&v.overview; idx:=&v.index
    ui.begin_panel(ctx,"Detail sites"); defer ui.end_panel(ctx)
    if memory_partial_outcome(v,-1) { row(ctx); ui.text(ctx,"Incomplete analysis · findings cover the traced paths only.") }
    if v.tracking.panel { tracking_details(a); return }
    if v.path_choice.valid {
        path:=memory_selected_path(v,v.path_choice)
        if len(path.steps)==0 && path.stop!=.Complete {
            row(ctx,44); ui.text(ctx,fmt.tprintf("No supported step · %s",memory_trace_reason(path)))
        } else if v.path_choice.selection.kind==.Outcome && path.lifetime.state!=.None {
            row(ctx,42); ui.text(ctx,memory_lifetime_detail(a,path.lifetime))
        }
    }
    if memory_map_shows_details(v) { memory_map_details(a); return }
    if v.page==.Map { row(ctx); ui.text(ctx,"Select a card or link on the map to inspect its outcome records or indexed stores."); return }
    if v.item<0 { row(ctx); ui.text(ctx,"Select a row above to list its source sites."); return }
    subject:=v.subject; allocator:= -1
    switch v.overview_section {
    case .Types: memory_type_details(a)
    case .Borrows:
        if v.item<len(o.borrows) { memory_borrow_group(a,v.item) }
    case .Warnings,.Notes:
        if v.item>=len(o.warnings) { return }
        w:=o.warnings[v.item]
        row(ctx); ui.heading(ctx,memory_level_label(memory_finding_level(o,w)))
        row(ctx,44); ui.text(ctx,memory_warning_title(o,w))
        if consequence:=memory_warning_consequence(a,w); consequence!="" { row(ctx,22); ui.text(ctx,consequence) }
        memory_warning_paths(a)
        memory_review_editor(a)
        tracking_site_note(a,tracking_warning_source(v,w),true)
        switch w.kind {
        case .Boundary_Cleanup:
            event:=idx.boundaries[w.boundary]
            row(ctx,44); ui.text(ctx,event.explanation)
            row(ctx,42); ui.text(ctx,event.reference)
            memory_detail_group(a,"Ownership and subsequent cleanup",[]e.Cleanup_Site{w.related,w.site},1000)
        case .Async_Lifetime:
            memory_async_group(a,[]int{w.async_row})
        case .Temp_Escape:
            memory_detail_group(a,"Store",[]e.Cleanup_Site{w.site},1000)
            subject=w.reset_subject; allocator=w.allocator
        case .No_Release:
            owner:=&o.owners[w.owner]
            memory_detail_group(a,"Stores with no release for some or all of their memory",memory_access_sites(idx.stores[:],owner.unreleased_stores[:]),1000,kind=.Store,indices=owner.unreleased_stores[:])
            row(ctx,44); ui.text(ctx,"Odviser found no effective release for the listed memory on one or more paths. See the allocation outcomes and their cleanup requirements.")
        case .Use_After_Free,.Double_Free:
            if w.borrow_row>0 { memory_borrow_group(a,w.borrow_row-1); break }
            memory_detail_group(a,"Backing may move here" if w.backing_move else "Earlier release" if w.possible else "Released here",[]e.Cleanup_Site{w.related},1000)
            memory_detail_group(a,"Used again here" if w.kind==.Use_After_Free else "Released again here",[]e.Cleanup_Site{w.site},2000)
            row(ctx,44)
            if w.backing_move { ui.text(ctx,"The saved address points into the original backing. If the allocator moved the buffer, this access reaches the old address.") }
            else if w.backing_access { ui.text(ctx,"This access can reach released array storage. A slice or element pointer still refers to the old backing after the descriptor is cleared.") }
            else if len(w.ordered_steps)>0 { ui.text(ctx,"Both operations reach this allocation. The evidence path shows the release, the synchronous calls in execution order, and the later access.") }
            else { ui.text(ctx,"The value is the same binding, and this code can run after the release on some path. A release inside a called procedure counts when it frees that parameter.") }
        case .Allocator_Mismatch:
            memory_detail_group(a,"Release",[]e.Cleanup_Site{w.site},1000)
            if w.allocator>=0 { memory_allocations_by_fate(a,o.allocators[w.allocator].allocations[:],2000,w.allocator) }
            row(ctx,44)
            switch memory_warning_route(o,w) {
            case .Wrong_Handle,.Forgotten: ui.text(ctx,"The tracker skips the backing free when its map has no entry for the pointer. The configured bad-free callback runs if present.")
            case .Possibly_Forgotten: ui.text(ctx,"Clearing the tracker on this path can remove the entry before the free.")
            case .Bypassed: ui.text(ctx,"This call goes through the backing allocator directly. Its free capability determines the storage lifetime. The bypassed tracker keeps a stale entry.")
            case .Resize_Uncertain: ui.text(ctx,"The resize passed through a different tracker. It can move the allocation and register the returned address in that tracker. The old entry can become stale.")
            case .Normal,.Resize_Result: ui.text(ctx,"free and delete on a slice, string, or pointer use the allocator argument, or context.allocator when it is omitted. Pass the allocator that allocated the memory.")
            }
        case .Arena_Release:
            noop:=w.allocator>=0 && o.allocators[w.allocator].caps[.Free]==.No_Effect
            memory_detail_group(a,"Free leaves storage live" if noop else "Unsupported free",[]e.Cleanup_Site{w.site},1000)
            subject=w.reset_subject; allocator=w.allocator
        case .Possible_Release:
            memory_detail_group(a,"Possible release",[]e.Cleanup_Site{w.site},1000)
        case .Unreleased:
            memory_detail_group(a,"Allocation",[]e.Cleanup_Site{idx.allocations[w.allocation].site},1000)
            if w.has_related { memory_detail_group(a,"Call where no release was traced",[]e.Cleanup_Site{w.site},2000) }
            subject={.Allocation,w.allocation}; allocator=w.allocator
            row(ctx,44); ui.text(ctx,"Odviser found no effective release, persistent owner, or handoff for this instance. Deleting a container targets its backing storage. Owned elements need their own cleanup.")
        case .Context_Result:
            memory_detail_group(a,"Procedure",[]e.Cleanup_Site{w.site},1000)
            sites:[dynamic]e.Cleanup_Site; sites.allocator=context.temp_allocator
            ids:=make([dynamic]int,context.temp_allocator)
            if w.allocator>=0 { for i in o.allocators[w.allocator].allocations { if idx.allocations[i].site.entry==w.site.entry { append(&sites,idx.allocations[i].site); append(&ids,i) } } }
            memory_detail_group(a,"Allocations in this procedure",sites[:],2000,kind=.Allocation,indices=ids[:])
        }
    case .Allocators:
        if v.item>=len(o.allocators) { return }
        x:=&o.allocators[v.item]
        row(ctx); ui.label(ctx,memory_allocator_counts(x^))
        allocator=v.item
        memory_allocator_contract(a,v.item)
        if subject.kind==.None { memory_reset_sites(a,"Resets",x.resets[:],1000) }
        memory_detail_group(a,"Stores into fields or globals",memory_access_sites(idx.stores[:],x.stores[:]),100000,kind=.Store,indices=x.stores[:])
        memory_detail_group(a,"Releases",memory_release_sites(idx.releases[:],x.releases[:]),200000)
        memory_allocations_by_fate(a,x.allocations[:],300000,v.item)
    case .Owners:
        if v.item>=len(o.owners) { return }
        owner:=&o.owners[v.item]
        row(ctx,44); ui.text(ctx,memory_owner_detail(o,owner^))
        memory_ownership_group(a,slot=owner.slot)
        memory_detail_group(a,"Stores",memory_access_sites(idx.stores[:],owner.stores[:]),1000,kind=.Store,indices=owner.stores[:])
        if owner.status==.Temp_Escape && owner.has_context {
            memory_detail_group(a,"Context memory stored without a release",memory_access_sites(idx.stores[:],owner.unreleased_stores[:]),300000,kind=.Store,indices=owner.unreleased_stores[:])
        }
        memory_detail_group(a,"Releases",memory_release_sites(idx.releases[:],owner.releases[:]),100000)
        memory_detail_group(a,"Possible releases",memory_release_sites(idx.releases[:],owner.possible_releases[:]),200000)
    case .Procedures:
        if v.item>=len(o.procedures) { return }
        p:=&o.procedures[v.item]
        if v.has_site && subject.kind==.Allocation {
            row(ctx); ui.caption(ctx,memory_site_status(v,subject.index))
        }
        row(ctx,44); ui.text(ctx,memory_procedure_detail(a,p^))
        memory_async_group(a,p.async_rows[:])
        memory_indirect_group(a,p.indirect[:])
        if len(p.boundaries)>0 {
            row(ctx,25); ui.heading(ctx,"Library and foreign API effects")
            for i in p.boundaries {
                event:=idx.boundaries[i]; site:=event.site
                site.label=fmt.tprintf("%v · %s",event.kind,event.site.text)
                if cleanup_evidence_row(a,site,9000000+i,v.has_site && v.site==event.site && v.boundary==i) {
                    v.site=event.site; v.boundary=i; v.has_site=true; v.path_choice={}; v.subject={}; v.site_reset= -1; v.path_step= -1
                }
                if v.has_site && v.site==event.site && v.boundary==i {
                    row(ctx,52); ui.text(ctx,event.explanation)
                    row(ctx,42); ui.text(ctx,event.reference)
                }
            }
        }
        memory_ownership_group(a,entry=p.entry)
        memory_allocations_by_fate(a,p.allocations[:],1000)
        for fate in e.Memory_Fate {
            calls:=make([dynamic]e.Memory_Call_Result,context.temp_allocator)
            for x in p.call_results { if x.outcome.fate==fate { append(&calls,x) } }
            memory_call_group(a,fmt.tprintf("Calls: %s",memory_fate_title(fate)),calls[:],6000000+int(fate)*100000)
        }
        memory_detail_group(a,"Releases",memory_release_sites(idx.releases[:],p.releases[:]),1000000)
        memory_detail_group(a,"Possible releases",memory_release_sites(idx.releases[:],p.possible_releases[:]),1100000)
    }
    memory_subject_resets(a,subject,allocator)
}
// The Memory overview has its own divider position on each page. Lists put
// findings and lifecycles in the details pane, which needs more room than
// the console under a graph, so those pages start at half the tab's height.
// The map is read above the divider and keeps most of the height.
MEMORY_DETAILS_SHARE :: [Memory_Page]f32{.Overview=0.5,.Resets=0.5,.Map=0.3,.Handoffs=0.5,.Invalidation=0.5}
MEMORY_LIST_MIN_HEIGHT :: 142 // three rows
memory_details_height :: proc(a:^Editor,h:f32) -> f32 {
    page:=a.cleanup_review.page
    share:=a.memory_details_share[page]
    height:=memory_tab_height(h)*share
    if share<=0 {
        defaults:=MEMORY_DETAILS_SHARE
        height=memory_tab_height(h)*defaults[page]
        // In a small window, half the tab can end above the first finding.
        // A divider the user placed stays where they put it.
        if top:=a.cleanup_review.list_top; page==.Overview && top>0 {
            height=min(height,memory_tab_height(h)-f32(top+MEMORY_LIST_MIN_HEIGHT+a.ui.style.padding))
        }
    }
    return clamp(height,BOTTOM_PANEL_MIN,max(BOTTOM_PANEL_MIN,h-BOTTOM_PANEL_TOP_RESERVE))
}
memory_tab_height :: proc(h:f32) -> f32 { return max(1,h-24-f32(44+EDITOR_TAB_BAR_HEIGHT)) }
// Where the bottom divider sits for the active tab.
bottom_panel_height :: proc(a:^Editor,h:f32) -> f32 {
    return memory_details_height(a,h) if cleanup_tab_active(a) else a.bottom_height
}
cleanup_review_ui :: proc(a:^Editor,w,h:f32) {
    prepare_cleanup_review(a)
    x:=a.graph_workspace.x; width:=a.graph_workspace.width; y:=f32(44+EDITOR_TAB_BAR_HEIGHT)
    height:=memory_details_height(a,h)
    bottom:=h-height-24
    lower:=gfx.Rectangle{x,bottom+ui.SPLITTER_WIDTH,width,max(1,height-ui.SPLITTER_WIDTH)}
    upper:=gfx.Rectangle{x,y,width,max(1,bottom-y)}
    if !a.cleanup_review.ready {
        memory_overview_progress(a,upper)
        return
    }
    if a.cleanup_review.page==.Invalidation {
        memory_invalidation_panel(a,upper)
        memory_invalidation_details(a,lower)
    } else if a.cleanup_review.page==.Handoffs {
        memory_handoff_panel(a,upper)
        memory_handoff_details(a,lower)
    } else if a.cleanup_review.page==.Map {
        if a.catalog!=nil { memory_details_panel(a,lower) }
        memory_map_panel(a,upper)
    } else if a.cleanup_review.page==.Overview {
        if a.catalog!=nil { memory_details_panel(a,lower) }
        memory_overview_panel(a,upper)
    } else {
        v:=&a.cleanup_review
        if v.reset<0 && len(v.index.resets)>0 { request_cleanup_reset(v,0) }
        if a.catalog!=nil { cleanup_reset_list(a,lower) }
        cleanup_result_panel(a,upper)
    }
    cleanup_evidence_inspector(a,w,h)
}
