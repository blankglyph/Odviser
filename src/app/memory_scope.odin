package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:sync"
import "core:thread"
import e "../engine"
import ui "../ui"

Memory_Scope_View :: struct {
    ready,show_uncertain:bool,
    picker:Memory_Scope_Picker,
    graph:e.Memory_Scope_Graph,
    full:e.Memory_Overview,
    full_map:Memory_Map,
    full_types:e.Memory_Type_Index,
    full_claims:map[int][dynamic]int,
    projection:e.Memory_Projection,
    arena:^mem.Dynamic_Arena, // holds the projection and everything derived from it
    build:^Memory_Scope_Build,
    // Shared by every scope. Only a running build may change them.
    lookup:e.Memory_Evidence_Index, lookup_arena:mem.Dynamic_Arena,
    traces:e.Memory_Scope_Traces,
}

// A projection under construction. It reads the full analysis and writes its
// own arena, so the window can keep showing the previous scope meanwhile.
Memory_Scope_Build :: struct {
    scope:^Memory_Scope_View, catalog:^e.Catalog, choice:e.Memory_Scope,
    worker:^thread.Thread, stop:bool,
    progress:e.Memory_Scope_Progress,
    index:e.Cleanup_Index, // the full index with this build's stop flag
    lookup:e.Memory_Evidence_Index,
    arena:^mem.Dynamic_Arena,
    projection:e.Memory_Projection, claims:map[int][dynamic]int, map_model:Memory_Map,
}

memory_scope_prepare :: proc(a:^Editor) {
    v:=&a.cleanup_review; s:=&v.scope
    if s.ready { return }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    s.graph=e.memory_scope_graph(&v.index)
    s.full=v.overview; s.full_map=v.map_model; s.full_types=v.index.type_memory
    s.full_claims=v.index.ownership_by_slot
    if v.lookup.index!=nil {
        s.lookup=v.lookup; s.lookup.index=&v.index; s.lookup.overview=&s.full
    }
    s.projection.reach=e.memory_reach(&v.index,a.catalog,&s.graph,{})
    heap:=runtime.heap_allocator()
    s.arena=new(mem.Dynamic_Arena,heap); mem.dynamic_arena_init(s.arena,heap,heap)
    mem.dynamic_arena_init(&s.lookup_arena,heap,heap)
    s.ready=true
}

memory_scope_allocator :: proc(v:^Cleanup_Review_View)->mem.Allocator {
    if v.scope.ready { return mem.dynamic_arena_allocator(v.scope.arena) }
    return mem.dynamic_arena_allocator(&v.index_arena)
}

memory_section_counts :: proc(v:^Cleanup_Review_View) {
    p:=&v.scope.projection; o:=&v.overview
    v.section_counts={}; counts:=&v.section_counts
    for w in o.warnings { counts[memory_warning_section(w.kind)]+=1 }
    counts[.Procedures]=len(o.procedures)
    if p.reach.scope.kind==.Project {
        counts[.Allocators]=len(o.allocators); counts[.Owners]=len(o.owners)
        counts[.Borrows]=len(o.borrows); counts[.Types]=len(v.index.type_memory.records)
        return
    }
    counts[.Allocators]=len(p.visible_allocators); counts[.Borrows]=len(p.visible_borrows)
    for owner in o.owners { if len(owner.stores)>0 { counts[.Owners]+=1 } }
    for record in v.index.type_memory.records { if len(record.fields)>0 { counts[.Types]+=1 } }
}

memory_scope_begin :: proc(a:^Editor,choice:e.Memory_Scope)->^Memory_Scope_Build {
    v:=&a.cleanup_review; s:=&v.scope; heap:=runtime.heap_allocator()
    b:=new(Memory_Scope_Build,heap)
    b.scope=s; b.catalog=a.catalog; b.choice=choice; b.lookup=s.lookup
    b.index=v.index; b.index.type_memory=s.full_types; b.index.ownership_by_slot=s.full_claims; b.index.stop=&b.stop
    b.arena=new(mem.Dynamic_Arena,heap); mem.dynamic_arena_init(b.arena,heap,heap)
    return b
}

memory_scope_build :: proc(b:^Memory_Scope_Build) {
    s:=b.scope; scoped:=b.choice.kind!=.Project
    if scoped && b.lookup.index==nil {
        context.allocator=mem.dynamic_arena_allocator(&s.lookup_arena)
        b.lookup=e.memory_evidence_index(&b.index,&s.full)
    }
    if b.lookup.index!=nil { b.lookup.index=&b.index }
    context.allocator=mem.dynamic_arena_allocator(b.arena)
    reach:=e.memory_reach(&b.index,b.catalog,&s.graph,b.choice)
    b.projection=e.memory_project_scope(&b.index,&s.full,&b.lookup,&s.traces,reach,&b.progress)
    if !scoped || sync.atomic_load(&b.stop) { return }
    b.claims=make(map[int][dynamic]int)
    for slot,ids in s.full_claims {
        rows:[dynamic]int
        for i in ids { if e.memory_scope_related(&b.projection,&b.index,b.index.ownership[i].site) { append(&rows,i) } }
        if len(rows)>0 { b.claims[slot]=rows }
    }
    b.map_model=build_memory_map(&b.index,&b.projection.overview)
}

// Wait for the worker and keep what later scopes can reuse. The arena is
// already gone from the build if its projection was published.
memory_scope_end :: proc(v:^Cleanup_Review_View,b:^Memory_Scope_Build) {
    s:=&v.scope; heap:=runtime.heap_allocator()
    if b.worker!=nil { thread.destroy(b.worker) }
    if b.lookup.index!=nil { s.lookup=b.lookup; s.lookup.index=&v.index; s.lookup.overview=&s.full }
    if b.arena!=nil { mem.dynamic_arena_destroy(b.arena); free(b.arena,heap) }
    free(b,heap)
}

memory_scope_publish :: proc(v:^Cleanup_Review_View,b:^Memory_Scope_Build) {
    s:=&v.scope
    // Release rows of the previous projection before its arena. Stable source
    // IDs remain valid. Visible outcome ordinals can change.
    clear_memory_reviews(&v.reviews)
    mem.dynamic_arena_destroy(s.arena); free(s.arena,runtime.heap_allocator())
    s.arena=b.arena; b.arena=nil
    s.projection=b.projection
    scoped:=b.choice.kind!=.Project
    v.overview=s.projection.overview if scoped else s.full
    v.index.type_memory=s.projection.types if scoped else s.full_types
    v.index.ownership_by_slot=b.claims if scoped else s.full_claims
    v.map_model=b.map_model if scoped else s.full_map
    v.generation+=1
    v.lookup=b.lookup
    if v.lookup.index!=nil { v.lookup.index=&v.index; v.lookup.overview=&v.overview }
    v.paths={}; v.field_alternatives={}; v.map_pick={}; v.cached_subject={}
    v.compare_paths=false; v.lifecycle_unfolded={}; v.lifecycle_reveal={}; v.lifecycle_fold={}
    v.tracking.panel=false; v.filter_menu={}
    v.selection={item= -1,site_reset= -1,path_step= -1}
    for &list in v.lists { list={filter=list.filter,saved=v.selection,restore_scroll=true} }
    memory_section_counts(v)
}

// Apply a scope before returning. The dialog uses service_memory_scope for
// anything narrower than the whole project.
memory_scope_apply :: proc(a:^Editor,choice:e.Memory_Scope) {
    memory_scope_prepare(a)
    v:=&a.cleanup_review; s:=&v.scope
    s.show_uncertain=false
    memory_scope_cancel(v)
    if a.popup==.MemoryScope { close_popup(a) }
    if s.projection.reach.scope==choice { return }
    // A cancelled build may still be using the shared traces.
    if b:=s.build; b!=nil && choice.kind!=.Project { s.build=nil; memory_scope_end(v,b) }
    b:=memory_scope_begin(a,choice)
    memory_scope_build(b)
    memory_scope_publish(v,b)
    memory_scope_end(v,b)
}

memory_scope_cancel :: proc(v:^Cleanup_Review_View) {
    v.scope.picker.applying=false
    if b:=v.scope.build; b!=nil { sync.atomic_store(&b.stop,true) }
}

// Start the scope requested in the dialog, and publish it once it is ready.
// A cancelled build finishes on its own time before another one starts.
service_memory_scope :: proc(a:^Editor) {
    v:=&a.cleanup_review; s:=&v.scope; p:=&s.picker
    if !s.ready { return }
    if a.popup!=.MemoryScope { memory_scope_cancel(v) }
    if b:=s.build; b!=nil {
        if !thread.is_done(b.worker) { return }
        s.build=nil
        ready:= !sync.atomic_load(&b.stop)
        if ready { memory_scope_publish(v,b) }
        memory_scope_end(v,b)
        if ready { p.applying=false; s.show_uncertain=false; close_popup(a); return }
    }
    if !p.applying || v.pending!=nil { return }
    if p.pick==s.projection.reach.scope { close_popup(a); return }
    context.allocator=runtime.heap_allocator()
    b:=memory_scope_begin(a,p.pick)
    b.worker=thread.create(proc(t:^thread.Thread) { memory_scope_build((^Memory_Scope_Build)(t.data)) },name="Memory scope")
    if b.worker==nil { memory_scope_end(v,b); memory_scope_apply(a,p.pick); return }
    b.worker.data=b; s.build=b; thread.start(b.worker)
}

// Retire the worker before the index and catalog it reads.
clear_memory_scope :: proc(v:^Cleanup_Review_View) {
    s:=&v.scope
    if !s.ready { return }
    memory_scope_cancel(v)
    if b:=s.build; b!=nil { s.build=nil; memory_scope_end(v,b) }
    e.delete_memory_scope_traces(&s.traces)
    mem.dynamic_arena_destroy(&s.lookup_arena)
    mem.dynamic_arena_destroy(s.arena); free(s.arena,runtime.heap_allocator())
}

memory_scope_label :: proc(a:^Editor,choice:e.Memory_Scope)->string {
    switch choice.kind {
    case .Project: return "Whole project"
    case .Entry: return fmt.tprintf("Entry · %s",memory_procedure_title(a,choice.entry))
    case .Package: return fmt.tprintf("Package · %s",memory_list_place(a,choice.entry).pkg)
    case .Subtree:
        site:=a.cleanup_review.index.call_sites[choice.call]
        return fmt.tprintf("Subtree · %s · %s:%d",memory_first_line(site.text),memory_site_place(a,site),site.source.column)
    }
    return ""
}

Memory_Scope_Action :: enum { Scope, Uncertain, Runtime, Review }

memory_scope_toolbar :: proc(a:^Editor,overview_actions:bool) {
    ctx:=&a.ui; v:=&a.cleanup_review; s:=&v.scope
    r:=&s.projection.reach
    runtime,review:=v.tracking.panel,v.reviews.panel && !v.tracking.panel
    labels:[Memory_Scope_Action]string
    labels[.Scope]=fmt.tprintf("Scope · %s",memory_scope_label(a,r.scope))
    if count:=len(r.uncertain); count>0 { labels[.Uncertain]=fmt.tprintf("Uncertain reach (%d)",count) }
    if overview_actions {
        labels[.Runtime]="Return to static overview" if runtime else "Runtime observations"
        labels[.Review]="Return to list" if review else "Review and export"
    }

    height :: 26
    inset :: 4
    spacing:=ctx.style.spacing
    available:=max(1,ui.get_layout(ctx).body.w-2*inset)
    width :: proc(ctx:^ui.Context,label:string) -> i32 { return ctx.text_width(ctx.style.font,label)+4*ctx.style.padding }
    widths:[Memory_Scope_Action]i32
    total:= -spacing
    for label,action in labels {
        if label=="" { continue }
        widths[action]=width(ctx,label)
        total+=widths[action]+spacing
    }
    if overview_actions && total>available {
        total-=widths[.Runtime]+widths[.Review]
        labels[.Runtime]="Runtime"; labels[.Review]="Review"
        widths[.Runtime]=width(ctx,labels[.Runtime]); widths[.Review]=width(ctx,labels[.Review])
        total+=widths[.Runtime]+widths[.Review]
    }
    order:=[4]Memory_Scope_Action{.Scope,.Uncertain,.Runtime,.Review}
    if overview_actions && total>available { order={.Scope,.Runtime,.Review,.Uncertain} }

    // The band fills the panel. The buttons occupy only their measured widths.
    cells:[Memory_Scope_Action]ui.Rect
    x,y:i32
    for action in order {
        w:=min(widths[action],available)
        if w<=0 { continue }
        if x>0 && x+w>available { x=0; y+=height+spacing }
        cells[action]={x,y,w,height}
        x+=w+spacing
    }
    row(ctx,y+height+2*inset)
    bar:=ui.layout_next(ctx)
    ui.draw_rect(ctx,bar,ctx.style.colors[.CHROME])
    ui.draw_rect(ctx,{bar.x,bar.y+bar.h-1,bar.w,1},ctx.style.colors[.BORDER])

    for action in order {
        cell:=cells[action]
        if cell.w<=0 { continue }
        cell.x+=bar.x+inset; cell.y+=bar.y+inset
        label:=fit_text(labels[action],f32(max(0,cell.w-2*ctx.style.padding)),ui_font_size(ctx.style.font))
        active:=false
        switch action {
        case .Scope: active=a.popup==.MemoryScope
        case .Uncertain: active=s.show_uncertain
        case .Runtime: active=runtime
        case .Review: active=review
        }
        ui.layout_set_next(ctx,cell,false)
        ui_id(ctx,action)
        clicked:=ui.action_button(ctx,label,true,active)
        ui.pop_id(ctx)
        if !clicked { continue }
        switch action {
        case .Scope:
            a.popup=.MemoryScope; s.show_uncertain=false
            memory_scope_picker_open(a,r.scope.kind)
        case .Uncertain:
            s.show_uncertain=!s.show_uncertain
        case .Runtime:
            v.tracking.panel=!runtime; v.reviews.panel=false; s.show_uncertain=false
        case .Review:
            v.reviews.panel=!review; v.tracking.panel=false; s.show_uncertain=false
        }
    }
}

memory_scope_controls :: proc(a:^Editor,actions:=false)->bool {
    ctx:=&a.ui; v:=&a.cleanup_review; s:=&v.scope
    memory_scope_prepare(a)
    r:=&s.projection.reach
    memory_scope_toolbar(a,actions)
    if s.show_uncertain {
        row(ctx,38); ui.text(ctx,"Reachability may be incomplete. These indirect calls have unresolved targets or effects. Known project targets are included.")
        row(ctx,-1); ui.begin_panel(ctx,"Scope indirect calls"); defer ui.end_panel(ctx)
        for i in r.uncertain {
            record:=v.index.indirect[i]; site:=v.index.call_sites[record.call]
            reason:=e.memory_call_reason(record.reason)
            if reason=="" { reason="Target set may be incomplete" }
            if memory_overview_row(a,fmt.tprintf("%s · %s",site.text,reason),memory_site_place(a,site),i,false) {
                request_memory_site(a,site,.Source,false)
            }
        }
        return true
    }
    if s.projection.incomplete { row(ctx,22); ui.text(ctx,"Partial scope · the value search reached its limit.") }
    return false
}
