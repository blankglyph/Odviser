package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Memory_Invalidation_View :: struct {
    ready,selected,choosing:bool,
    index:e.Invalidation_Index,
    order:[]int,
    event:int,
    evidence:e.Cleanup_Site,
    filter:Text_Buffer,
    arena:mem.Dynamic_Arena,
    result:e.Invalidation_Result,
}

memory_invalidation_prepare :: proc(v:^Cleanup_Review_View) {
    m:=&v.invalidation
    if m.ready { return }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    m.index=e.invalidation_index(&v.index,&v.overview)
    m.order=make([]int,len(m.index.events))
    for &id,i in m.order { id=i }
    context.user_ptr=m
    slice.sort_by(m.order,proc(i,j:int)->bool {
        events:=(^Memory_Invalidation_View)(context.user_ptr).index.events
        a,b:=events[i],events[j]
        if a.site.source.file!=b.site.source.file { return a.site.source.file<b.site.source.file }
        if a.site.source.offset!=b.site.source.offset { return a.site.source.offset<b.site.source.offset }
        if a.site.order!=b.site.order { return a.site.order<b.site.order }
        return a.kind<b.kind
    })
    m.ready=true
}
memory_invalidation_select :: proc(v:^Cleanup_Review_View,id:int) {
    m:=&v.invalidation
    if !m.selected { mem.dynamic_arena_init(&m.arena,runtime.heap_allocator(),runtime.heap_allocator()) }
    if !m.selected || m.event!=id {
        mem.dynamic_arena_free_all(&m.arena)
        context.allocator=mem.dynamic_arena_allocator(&m.arena)
        m.result=e.memory_invalidation(&v.index,&v.overview,&m.index,id)
    }
    m.event=id; m.selected=true; m.choosing=false; m.evidence=m.index.events[id].site
    v.page=.Invalidation
}

memory_invalidation_button :: proc(a:^Editor,site:e.Cleanup_Site) {
    v:=&a.cleanup_review; m:=&v.invalidation
    if !v.ready || site.source.file=="" { return }
    memory_invalidation_prepare(v)
    candidates:=m.index.by_source[site.source]
    for id in candidates {
        s:=m.index.events[id].site
        if s.entry!=site.entry || s.order!=site.order && len(candidates)>1 { continue }
        row(&a.ui); if button(&a.ui,"What becomes invalid here?") {
            if cleanup_tab_active(a) { memory_invalidation_select(v,id) }
            else { a.tabs.request={kind=.MemoryOverview,invalidation_event=id+1} }
        }
        return
    }
}

memory_invalidation_ref_title :: proc(v:^Cleanup_Review_View,r:e.Invalidation_Reference)->string {
    site:=v.invalidation.index.events[v.invalidation.event].site
    if e.memory_runs_after(&v.index,site,r.site) { return "Reference traced after event" }
    return "Potentially affected reference" if r.possible else "Affected reference"
}

memory_invalidation_panel :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review; m:=&v.invalidation
    if !panel(ctx,"What becomes invalid here?",rect) { return }; defer ui.end_window(ctx)
    memory_page_tabs(a)
    memory_invalidation_prepare(v)
    if m.selected {
        event:=m.index.events[m.event]
        ui.layout_row(ctx,[]i32{-150,140},30)
        ui.heading(ctx,e.invalidation_title(event.kind))
        if button(ctx,"Choose event") { m.choosing=!m.choosing }
        if !m.choosing {
            if memory_overview_row(a,event.site.text,memory_site_place(a,event.site),m.event,m.evidence==event.site) { m.evidence=event.site }
            explanation:string
            switch event.kind {
            case .Move: explanation="A successful resize may move the backing storage. References to the old address remain valid if it stays in place."
            case .Scope: explanation="Addresses into this local storage become invalid when the scope exits."
            case .Reset: explanation="A matching reset retires storage allocated in this allocator lifetime. A field can still hold its former address."
            case .Free: explanation="An effective release ends the lifetime of the backing allocation and every view into it."
            }
            row(ctx,44); ui.text(ctx,explanation)
            if !event.effective { row(ctx); ui.text(ctx,"The analyzer found no effective release at this site.") }
            else {
                if condition:=memory_condition_text(a,event.site,"This operation"); condition!="" { row(ctx); ui.text(ctx,condition) }
                else if event.possible && event.kind!=.Move { row(ctx); ui.text(ctx,"The invalidation depends on the path or allocator.") }
                row(ctx,22); ui.text(ctx,memory_invalidation_verdict(a))
            }
            if m.result.limited { row(ctx); ui.text(ctx,"Partial results. The evidence search reached its limit.") }
            memory_invalidation_diagram(a)
            return
        }
    }
    row(ctx,26)
    _=ui.textbox_raw(ctx,m.filter.bytes[:],&m.filter.length,ui.get_id(ctx,"Find event"),ui.layout_next(ctx),"Find an operation, procedure, or source location",leading_icon=.SEARCH)
    row(ctx,-1); ui.begin_panel(ctx,"Invalidating events"); defer ui.end_panel(ctx)
    hits:=0
    for id in m.order {
        ev:=m.index.events[id]; title:=fmt.tprintf("%s · %s",e.invalidation_title(ev.kind),ev.site.text)
        place:=memory_site_place(a,ev.site)
        if q:=text_get(&m.filter); q!="" && !e.fuzzy_match(q,fmt.tprintf("%s %s",title,place)) { continue }
        hits+=1
        if memory_overview_row(a,title,place,id,m.selected && m.event==id) { memory_invalidation_select(v,id); return }
    }
    if hits==0 { row(ctx); ui.text(ctx,"No matching events.") }
}

// One sentence on whether anything uses the retired storage afterwards. A
// reference only matters if it is read later, so name the first such use.
memory_invalidation_verdict :: proc(a:^Editor) -> string {
    m:=&a.cleanup_review.invalidation
    references,used:=0,0
    possible:=m.selected && m.event>=0 && m.event<len(m.index.events) && m.index.events[m.event].possible
    first:e.Invalidation_Reference
    for backing in m.result.backings {
        for r in backing.refs {
            references+=1
            if len(r.uses)==0 { continue }
            possible=possible || backing.possible || r.possible
            if used==0 { first=r }
            used+=1
        }
    }
    if m.result.limited && used==0 { return "Incomplete search. Later uses could not be ruled out." }
    if len(m.result.backings)==0 { return "No storage retired by this operation was traced." }
    if references==0 { return "No reference into the retired storage was traced." }
    if used==0 {
        return fmt.tprintf("%s %s into the retired storage, but no later use of %s was traced.",memory_count(references,"reference","references"),
            "points" if references==1 else "point","it" if references==1 else "them")
    }
    use:=first.uses[0]
    if possible || m.result.limited {
        coverage:="Incomplete search. " if m.result.limited else ""
        return fmt.tprintf("%sPossible later use of %d of %s. First traced use is %s at %s.",coverage,used,memory_count(references,"reference","references"),use.text,memory_short_place(use))
    }
    return fmt.tprintf("%d of %s %s used after this operation. The first is %s at %s.",used,memory_count(references,"reference","references"),
        "is" if used==1 else "are",use.text,memory_short_place(use))
}
memory_invalidation_diagram :: proc(a:^Editor) {
    ctx:=&a.ui; m:=&a.cleanup_review.invalidation
    row(ctx,-1); ui.begin_panel(ctx,fmt.tprintf("Storage diagram %d",m.event)); defer ui.end_panel(ctx)
    pair :: proc(a:^Editor,ref,use:e.Cleanup_Site,role:string,tint:ui.Color,conditional:bool,use_title:string) {
        ctx:=&a.ui; m:=&a.cleanup_review.invalidation
        row(ctx,45); area:=ui.layout_next(ctx)
        if ui.intersection(ui.clip(ctx),area).h<=0 { return }
        gap:i32=24; width:=max(40,(area.w-gap)/2)
        left:=ui.Rect{area.x,area.y,width,area.h}
        right:=ui.Rect{area.x+width+gap,area.y,width,area.h}
        middle:=f32(area.y+area.h/2)
        ui.draw_wire(ctx,{f32(left.x+left.w),middle},{f32(right.x),middle},2,tint,dashed=conditional || use.source.file=="")
        for site,i in ([2]e.Cleanup_Site{ref,use}) {
            rect:=left if i==0 else right
            known:=site.source.file!=""
            if known && ui.button_pressed(ctx,ui.get_id(ctx,i),rect) { m.evidence=site }
            memory_map_card(ctx,rect,role if i==0 else use_title,site.text if known else "Search incomplete" if m.result.limited else "No later use traced","",tint,
                            known && site==m.evidence,known && ui.hot(ctx,rect),!known)
        }
    }
    for b,i in m.result.backings {
        ui.push_id(ctx,i)
        memory_invalidation_site_row(a,"Possible backing storage" if b.possible else "Backing storage",b.site)
        for ref,j in b.refs {
            ui.push_id(ctx,j)
            role:=memory_invalidation_ref_title(&a.cleanup_review,ref)
            if len(ref.uses)==0 { pair(a,ref.site,{},role,MEMORY_UNCERTAIN,ref.possible,"First later use") }
            for use,k in ref.uses {
                ui.push_id(ctx,k); pair(a,ref.site,use,role,MEMORY_UNCERTAIN,ref.possible,"First later use"); ui.pop_id(ctx)
            }
            ui.pop_id(ctx)
        }
        for clone,j in b.clones {
            ui.push_id(ctx,len(b.refs)+j)
            pair(a,clone.site,clone.use,"Clone in affected lifetime" if clone.shares_event else "Independent clone",
                 MEMORY_UNCERTAIN if clone.shares_event else MEMORY_EXISTING,clone.shares_event,"Later use of clone")
            ui.pop_id(ctx)
        }
        ui.pop_id(ctx)
    }
}

memory_invalidation_site_row :: proc(a:^Editor,role:string,s:e.Cleanup_Site) {
    ctx:=&a.ui; m:=&a.cleanup_review.invalidation
    if s.source.file=="" { row(ctx); ui.text(ctx,fmt.tprintf("%s · source unresolved",role)); return }
    ui.push_id(ctx,role); defer ui.pop_id(ctx)
    if memory_overview_row(a,fmt.tprintf("%s · %s",role,s.text),memory_site_place(a,s),s.order,m.evidence==s) { m.evidence=s }
}
memory_invalidation_details :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review; m:=&v.invalidation
    if !panel(ctx,"Backing storage and references",rect) { return }; defer ui.end_window(ctx)
    if !m.selected { row(ctx); ui.text(ctx,"Select an event to see its backing storage and references."); return }
    row(ctx,-1); ui.begin_panel(ctx,fmt.tprintf("References for event %d",m.event)); defer ui.end_panel(ctx)
    if len(m.result.backings)==0 { row(ctx); ui.text(ctx,"No affected backing storage was traced for this event."); return }
    for backing,i in m.result.backings {
        ui.push_id(ctx,i)
        memory_invalidation_site_row(a,"Possible backing storage" if backing.possible else "Backing storage",backing.site)
        if len(backing.refs)==0 { row(ctx); ui.caption(ctx,"No affected reference traced.") }
        for ref,j in backing.refs {
            ui.push_id(ctx,j)
            memory_invalidation_site_row(a,memory_invalidation_ref_title(v,ref),ref.site)
            if ref.call!=0 {
                memory_invalidation_site_row(a,"Traced call",v.index.call_sites[ref.call])
            }
            if len(ref.uses)==0 { row(ctx); ui.caption(ctx,"Later uses unknown. Search incomplete." if m.result.limited else "No later use traced for this binding.") }
            for use in ref.uses { memory_invalidation_site_row(a,"First traced later use",use) }
            ui.pop_id(ctx)
        }
        for clone in backing.clones {
            memory_invalidation_site_row(a,"Independent clone",clone.site)
            row(ctx)
            if clone.shares_event { ui.text(ctx,"This clone has its own allocation in the same affected lifetime.") }
            else if clone.released.source.file!="" && e.memory_runs_after(&v.index,clone.released,m.index.events[m.event].site) {
                ui.text(ctx,"This clone had already reached its own release.")
            } else { ui.text(ctx,"This clone has separate backing storage with its own lifetime.") }
            if clone.use.source.file!="" { memory_invalidation_site_row(a,"Later use of clone",clone.use) }
            if clone.released.source.file!="" { memory_invalidation_site_row(a,"Clone’s own release",clone.released) }
        }
        ui.pop_id(ctx)
    }
}
memory_invalidation_inspector :: proc(a:^Editor) {
    ctx:=&a.ui; s:=a.cleanup_review.invalidation.evidence
    if s.source.file=="" { row(ctx); ui.text(ctx,"Select an event or a reference to inspect its source."); return }
    row(ctx); ui.label(ctx,a.catalog.entries[s.entry].name)
    source_location_preview(a,s.source)
    row(ctx,42); ui.text(ctx,short_text(s.text,500))
    memory_site_buttons(a,s,"Open source","Open procedure in Visual Code",follow_path=false)
}
