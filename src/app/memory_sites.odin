package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

// Linking can remove allocations. Once it finishes, publish only locations
// backed by the immutable catalog. The worker still owns all analysis rows.
Memory_Source_Site :: struct {
    entry,allocation:int,
    source:e.Source_Location,
}

publish_memory_sites :: proc(job:^Cleanup_Review_Build) {
    c:=job.catalog
    if c.unreadable_source!="" || len(job.index.allocations)==0 { return }
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    e.memory_progress_begin(&job.progress,.Checking)
    unreadable:string
    job.stale=e.count_changed_sources(c.root,&c.analysis_settings,c.sources[:],verify_content=true,
        imported_directories=c.imported_directories[:],stop=&job.stop,unreadable=&unreadable)>0
    if job.stale || unreadable!="" || sync.atomic_load(&job.stop) { return }
    seen:map[e.Source_Location]bool
    job.sites=make([dynamic]Memory_Source_Site,0,0,heap)
    job.sites_limited=e.memory_index_incomplete(&job.index) || len(job.index.summarized_containers)>0
    for &allocation,i in job.index.allocations {
        if sync.atomic_load(&job.stop) { return }
        s:=&allocation.site
        loc:=s.source
        if seen[loc] { continue }
        if s.entry<0 || s.entry>=len(c.entries) { job.sites_limited=true; continue }
        file:=c.entries[s.entry].file
        if file==nil || file.fullpath!=loc.file || loc.line<=0 || loc.column<=0 ||
           loc.offset<0 || loc.offset>=loc.end_offset || loc.end_offset>len(file.src) {
            job.sites_limited=true
            continue
        }
        loc.file=file.fullpath
        seen[loc]=true
        append(&job.sites,Memory_Source_Site{s.entry,i,loc})
    }
    sync.atomic_store(&job.sites_ready,true)
}

memory_sites_guarded :: proc(a:^Editor)->bool {
    index:=a.index_job
    if index==nil || a.catalog!=&index.catalog || e.is_stopping(index) || !catalog_syntax_ready(a) ||
       a.catalog.syntax_stale || a.persistence.scope_unreadable || index.source_guard.incomplete { return false }
    when ODIN_OS==.Windows { return len(index.source_guard.roots)>0 }
    else when ODIN_OS==.Linux { return index.source_guard.opened }
    else { return false }
}

// Check both when drawing and when dispatching a queued click. A guard
// notification hides the list until the ordinary background scan resolves it.
current_memory_sites :: proc(a:^Editor)->^Cleanup_Review_Build {
    job:=a.cleanup_review.pending
    if job==nil || job.catalog!=a.catalog || job.tests!=a.include_tests || sync.atomic_load(&job.stop) ||
       !sync.atomic_load(&job.sites_ready) || !memory_sites_guarded(a) { return nil }
    // This can replace the index and retire job.
    if !index_snapshot_current(a,a.index_job,true) || a.persistence.scope_unreadable { return nil }
    return job
}

memory_sites_panel :: proc(a:^Editor,job:^Cleanup_Review_Build) {
    ctx:=&a.ui
    context.allocator=context.temp_allocator
    row(ctx,24); ui.heading(ctx,"Allocation sites")
    row(ctx,24); ui.label(ctx,"Warnings and lifetimes pending. Select a verified location to open Source.")
    if len(job.sites)==0 {
        row(ctx); ui.caption(ctx,"Verified locations unavailable.")
        return
    }
    if job.sites_limited { row(ctx); ui.caption(ctx,"Limited index · some locations may be unavailable.") }
    row(ctx,-1); ui.begin_panel(ctx,"Verified allocation sites"); defer ui.end_panel(ctx)
    ui_id(ctx,a.cleanup_review.generation); defer ui.pop_id(ctx)
    pitch:=40+ctx.style.spacing
    row(ctx,i32(len(job.sites))*pitch)
    area:=ui.layout_next(ctx); clip:=ui.clip(ctx)
    first:=max(0,int((clip.y-area.y)/pitch))
    last:=min(len(job.sites),int((clip.y+clip.h-area.y)/pitch)+1)
    for i:=first; i<last; i+=1 {
        s:=job.sites[i]; loc:=s.source; entry:=&a.catalog.entries[s.entry]
        file,relative:=e.relative_path(a.catalog.root,loc.file)
        if !relative { file=loc.file }
        title:=fmt.tprintf("%s  ·  %s:%d:%d",entry.name,file,loc.line,loc.column)
        line:=entry.file.src[loc.offset:loc.end_offset]
        if end:=strings.index_byte(line,'\n'); end>=0 { line=line[:end] }
        r:=ui.Rect{area.x,area.y+i32(i)*pitch,area.w,40}
        if memory_overview_row_at(ctx,r,title,line,i,job.chosen_site==i+1) {
            a.tabs.request={kind=.MemorySite,site_generation=a.cleanup_review.generation,site_row=i+1}
        }
    }
}

open_pending_memory_site :: proc(a:^Editor,request:Tab_Request) {
    if !cleanup_tab_active(a) || request.site_generation!=a.cleanup_review.generation { return }
    job:=current_memory_sites(a)
    if job==nil || request.site_row<=0 || request.site_row>len(job.sites) { return }
    s:=job.sites[request.site_row-1]
    count:=len(a.tabs.items)
    open_source(a,s.source,.New_Tab,expected=a.catalog.entries[s.entry].file.src)
    if len(a.tabs.items)>count {
        job.chosen_site=request.site_row
        a.source_side_tab=.Inspector
        a.catalog_reveal_workspace=true
    }
}

memory_site_status :: proc(v:^Cleanup_Review_View,ai:int)->string {
    if v.overview.interrupted || ai<0 || ai>=len(v.overview.allocations) { return "Outcome unavailable" }
    allocation:=&v.overview.allocations[ai]
    if len(allocation.outcomes)==0 { return "Outcome unavailable" }
    if memory_has_limits(v) || memory_partial_outcome(v,ai) { return "Limited analysis · review the traced paths" }
    uncertain:=allocation.fate==.Mixed
    for x in allocation.outcomes {
        if x.limited || x.lifetime.state==.Incomplete || x.lifetime.stop==.Search_Limit {
            return "Limited analysis · review the traced paths"
        }
        if x.fate==.Unresolved || x.fate==.Possibly_Released || x.fate==.Handed_Off || x.fate==.Mixed ||
           e.memory_managed_fate(x.fate) && x.lifetime.state!=.Traced { uncertain=true }
    }
    if uncertain { return "Analysis complete · outcome uncertain" }
    return "Analysis complete · review outcomes below"
}

// A refresh can renumber entries. Keep no catalog pointers, outcomes or
// evidence across generations. Match only the exact source selection.
Memory_Site_Identity :: struct { offset:int, digest:[64]u8 }

memory_site_identity :: proc(c:^e.Catalog,tests:bool,entry:int,loc:e.Source_Location)->Memory_Site_Identity {
    if c==nil || entry<0 || entry>=len(c.entries) { return {} }
    d:=&c.entries[entry]
    if d.file==nil || d.file.fullpath!=loc.file || loc.offset<0 || loc.end_offset<=loc.offset || loc.end_offset>len(d.file.src) { return {} }
    context.allocator=context.temp_allocator
    key:=fmt.tprintf("%d\x00%v\x00%s\x00%s\x00%d\x00%s",c.analysis_configuration,tests,d.key,loc.file,loc.offset,d.file.src[loc.offset:loc.end_offset])
    return {loc.offset,review_revision(memory_digest(key))}
}

remember_memory_site :: proc(v:^Cleanup_Review_View)->Memory_Site_Identity {
    if v.ready {
        if v.page==.Overview && v.overview_section==.Procedures && v.has_site && v.subject.kind==.Allocation {
            return memory_site_identity(v.catalog,v.tests,v.site.entry,v.site.source)
        }
        return {}
    }
    if job:=v.pending; job!=nil && job.chosen_site>0 {
        s:=job.sites[job.chosen_site-1]
        return memory_site_identity(job.catalog,job.tests,s.entry,s.source)
    }
    return v.retained_site
}

restore_memory_site :: proc(v:^Cleanup_Review_View,job:^Cleanup_Review_Build) {
    previous:=v.retained_site; v.retained_site={}
    ai:= -1
    if job.chosen_site>0 && job.chosen_site<=len(job.sites) {
        s:=job.sites[job.chosen_site-1]
        if s.allocation>=len(v.index.allocations) { return }
        row:=v.index.allocations[s.allocation].site
        if row.entry!=s.entry || row.source!=s.source { return }
        ai=s.allocation
    } else if previous!={} {
        for &allocation,i in v.index.allocations {
            s:=&allocation.site
            if s.source.offset==previous.offset && memory_site_identity(v.catalog,v.tests,s.entry,s.source)==previous { ai=i; break }
        }
    }
    if ai<0 { return }
    site:=v.index.allocations[ai].site
    for p,i in v.overview.procedures {
        if p.entry!=site.entry { continue }
        v.page=.Overview
        memory_switch_list(v,.Procedures)
        memory_overview_select(v,i)
        v.has_site=true; v.site=site; v.subject={.Allocation,ai}
        v.lists[.Procedures].reveal=true
        return
    }
}
