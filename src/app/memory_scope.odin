package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import e "../engine"
import ui "../ui"

Memory_Scope_View :: struct {
    ready,show_uncertain:bool,
    mode:e.Memory_Scope_Kind,
    search:Text_Buffer,
    graph:e.Memory_Scope_Graph,
    full:e.Memory_Overview,
    full_map:Memory_Map,
    full_types:e.Memory_Type_Index,
    full_claims:map[int][dynamic]int,
    lookup:e.Memory_Evidence_Index,
    projection:e.Memory_Projection,
    arena:mem.Dynamic_Arena,
}

memory_scope_prepare :: proc(a:^Editor) {
    v:=&a.cleanup_review; s:=&v.scope
    if s.ready { return }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    s.graph=e.memory_scope_graph(&v.index)
    s.full=v.overview; s.full_map=v.map_model; s.full_types=v.index.type_memory
    s.full_claims=v.index.ownership_by_slot
    s.projection.reach=e.memory_reach(&v.index,a.catalog,&s.graph,{})
    mem.dynamic_arena_init(&s.arena,runtime.heap_allocator(),runtime.heap_allocator())
    s.ready=true
}

memory_scope_allocator :: proc(v:^Cleanup_Review_View)->mem.Allocator {
    if v.scope.ready { return mem.dynamic_arena_allocator(&v.scope.arena) }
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

memory_scope_apply :: proc(a:^Editor,choice:e.Memory_Scope) {
    memory_scope_prepare(a)
    v:=&a.cleanup_review; s:=&v.scope
    s.show_uncertain=false
    if a.popup==.MemoryScope { close_popup(a) }
    if s.projection.reach.scope==choice { return }
    // Restore the unfiltered data before releasing the previous projection.
    // Stable source IDs remain valid. Visible outcome ordinals can change.
    v.index.type_memory=s.full_types; v.index.ownership_by_slot=s.full_claims
    v.overview=s.full; v.map_model=s.full_map
    if s.lookup.index==nil {
        context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
        s.lookup=e.memory_evidence_index(&v.index,&s.full)
    }
    clear_memory_reviews(&v.reviews)
    mem.dynamic_arena_free_all(&s.arena)
    context.allocator=memory_scope_allocator(v)
    reach:=e.memory_reach(&v.index,a.catalog,&s.graph,choice)
    s.projection=e.memory_project_scope(&v.index,&s.full,&s.lookup,reach)
    if choice.kind!=.Project {
        v.overview=s.projection.overview
        v.index.type_memory=s.projection.types
        v.index.ownership_by_slot={}
        for slot,ids in s.full_claims {
            rows:[dynamic]int
            for i in ids { if e.memory_scope_related(&s.projection,&v.index,v.index.ownership[i].site) { append(&rows,i) } }
            if len(rows)>0 { v.index.ownership_by_slot[slot]=rows }
        }
        v.map_model=build_memory_map(&v.index,&v.overview)
    }
    v.generation+=1
    v.lookup=s.lookup; v.lookup.overview=&v.overview
    v.paths={}; v.field_alternatives={}; v.map_pick={}; v.cached_subject={}
    v.compare_paths=false; v.lifecycle_unfolded={}; v.lifecycle_reveal={}; v.lifecycle_fold={}
    v.tracking.panel=false; v.filter_menu={}
    v.selection={item= -1,site_reset= -1,path_step= -1}
    for &list in v.lists { list={filter=list.filter,saved=v.selection,restore_scroll=true} }
    memory_section_counts(v)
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
            a.popup=.MemoryScope; s.show_uncertain=false; s.search={}
            s.mode=r.scope.kind if r.scope.kind!=.Project else .Entry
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

memory_scope_picker_ui :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; s:=&v.scope
    if !v.ready || !s.ready || v.catalog!=a.catalog { close_popup(a); return }
    r:=&s.projection.reach
    columns(ctx,2 if ui.get_layout(ctx).body.w<460 else 4,27)
    if button(ctx,"Whole project") { memory_scope_apply(a,{}); return }
    kinds:=[3]string{"Entry procedure","Package","Call subtree"}
    for kind,i in ([3]e.Memory_Scope_Kind{.Entry,.Package,.Subtree}) {
        if ui.tab_button(ctx,kinds[i],s.mode==kind) { s.mode=kind; s.search={} }
    }
    row(ctx,25)
    changed:=.CHANGE in ui.textbox_raw(ctx,s.search.bytes[:],&s.search.length,ui.get_id(ctx,"Scope search"),ui.layout_next(ctx),"Search by procedure, package, call or file",leading_icon=.SEARCH)
    query:=text_get(&s.search)
    panel_name:=fmt.tprintf("Scope list %v",s.mode)
    if changed { ui.get_container(ctx,panel_name).scroll={} }
    row(ctx,-1); ui.begin_panel(ctx,panel_name); defer ui.end_panel(ctx)
    seen:=make(map[string]bool,context.temp_allocator)
    hits:=0
    for entry in s.graph.procedures {
        d:=&a.catalog.entries[entry]
        if s.mode==.Subtree {
            calls:=s.graph.calls[entry]
            for call in calls {
                // With no search, lay out offscreen rows without formatting
                // the source text and location of every call in the project.
                rect:ui.Rect
                if query=="" {
                    hits+=1; row(ctx,40); rect=ui.layout_next(ctx)
                    if ui.intersection(ui.clip(ctx),rect).h<=0 { continue }
                }
                site:=v.index.call_sites[call]
                title:=memory_first_line(site.text)
                detail:=fmt.tprintf("%s:%d",memory_site_place(a,site,mark_outside_scope=false),site.source.column)
                if query!="" {
                    if !e.fuzzy_match(query,fmt.tprintf("%s %s",title,detail)) { continue }
                    hits+=1; row(ctx,40); rect=ui.layout_next(ctx)
                    if ui.intersection(ui.clip(ctx),rect).h<=0 { continue }
                }
                if memory_overview_row_at(ctx,rect,title,detail,call,r.scope.kind==.Subtree && r.scope.call==call) {
                    memory_scope_apply(a,{kind=.Subtree,call=call}); return
                }
            }
            continue
        }
        choice:=e.Memory_Scope{kind=s.mode,entry=entry}
        title:=memory_procedure_title(a,entry)
        place:=memory_list_place(a,entry)
        detail:=fmt.tprintf("%s:%d",place.file,d.source.line)
        if s.mode==.Package {
            if seen[d.package_path] { continue }
            seen[d.package_path]=true
            choice.package_path=d.package_path; title=place.pkg; detail=d.package_path
        }
        if query!="" && !e.fuzzy_match(query,fmt.tprintf("%s %s",title,detail)) { continue }
        hits+=1
        if memory_overview_row(a,title,detail,entry,r.scope==choice) { memory_scope_apply(a,choice); return }
    }
    if hits==0 { row(ctx); ui.text(ctx,"No matching scope.") }
}
