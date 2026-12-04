package main

import "core:fmt"
import "core:mem"
import e "../engine"
import ui "../ui"

tracking_kind :: proc(kind:string)->string { return "Bad free" if kind=="bad_free" else "Outstanding allocation" }
tracking_overview :: proc(a:^Editor)->bool {
    v:=&a.cleanup_review; state:=&v.tracking; ctx:=&a.ui
    tracking_restore(a)
    row(ctx)
    if button(ctx,"Return to static overview" if state.panel else "Runtime observations") {
        state.panel=!state.panel; v.reviews.panel=false
    }
    if !state.panel { return false }
    row(ctx); _=ui.textbox_raw(ctx,state.input.bytes[:],&state.input.length,ui.get_id(ctx,"Tracking input"),ui.layout_next(ctx),"Tracking snapshot JSON path")
    row(ctx); if button(ctx,"Import snapshot") { _=tracking_import(a,text_get(&state.input)) }
    if state.conflict {
        row(ctx)
        if button(ctx,"Reload saved observations") { tracking_reload(a) }
    }
    o:=state.overlay
    if o==nil { row(ctx); ui.text(ctx,"Choose an Odin tracking allocator snapshot."); return true }
    row(ctx); ui.heading(ctx,fmt.tprintf("Run %s · %s",o.snapshot.run,o.snapshot.tracker))
    row(ctx,40); ui.text(ctx,fmt.tprintf("%s · %s · %d of %d observations matched a source site",
        o.snapshot.checkpoint,o.snapshot.target,o.matched,len(o.snapshot.records)))
    row(ctx,40); ui.text(ctx,"These observations identify source sites. Caller, branch and thread identity are unavailable.")
    if len(o.groups)==0 { row(ctx); ui.text(ctx,"The tracker recorded no outstanding blocks or bad frees at this checkpoint."); return true }
    tracking_pages(ctx,&state.page,len(o.groups),"sites")
    row(ctx,-1); ui.begin_panel(ctx,"Runtime sites"); defer ui.end_panel(ctx)
    for i in state.page*TRACKING_PAGE..<min(len(o.groups),(state.page+1)*TRACKING_PAGE) {
        g:=&o.groups[i]; r:=o.snapshot.records[g.records[0]]
        title:=fmt.tprintf("%s · %s · %d",tracking_kind(r.kind),r.procedure,len(g.records))
        detail:=fmt.tprintf("%s:%d:%d · %s",r.file,r.line,r.column,g.match)
        if memory_overview_row(a,title,detail,i,i==state.selected) { state.selected=i; state.record_page=0 }
    }
    return true
}
TRACKING_PAGE :: 25
tracking_pages :: proc(ctx:^ui.Context,page:^int,count:int,unit:string) {
    if count<=TRACKING_PAGE { return }
    columns(ctx,3,24)
    if button(ctx,fmt.tprintf("Previous %s",unit)) { page^=max(0,page^-1) }
    ui.label(ctx,fmt.tprintf("%d / %d",page^+1,(count+TRACKING_PAGE-1)/TRACKING_PAGE))
    if button(ctx,fmt.tprintf("Next %s",unit)) { page^=min((count-1)/TRACKING_PAGE,page^+1) }
}
tracking_details :: proc(a:^Editor) {
    state:=&a.cleanup_review.tracking; o:=state.overlay; ctx:=&a.ui
    if o==nil || state.selected<0 { row(ctx); ui.text(ctx,"Select a runtime observation to inspect it."); return }
    g:=&o.groups[state.selected]; r:=o.snapshot.records[g.records[0]]
    row(ctx); ui.heading(ctx,fmt.tprintf("%s · %s",tracking_kind(r.kind),o.snapshot.run))
    row(ctx); ui.text(ctx,fmt.tprintf("%s:%d:%d · %s",r.file,r.line,r.column,r.procedure))
    row(ctx,42); ui.text(ctx,g.comparison if g.match=="Matched" else g.match)
    if g.match=="Matched" {
        memory_site_buttons(a,g.site,"Open observed site in Source","Open observed site in graph",follow_path=false)
    }
    tracking_pages(ctx,&state.record_page,len(g.records),"records")
    for j in state.record_page*TRACKING_PAGE..<min(len(g.records),(state.record_page+1)*TRACKING_PAGE) {
        i:=g.records[j]; record:=o.snapshot.records[i]
        row(ctx); ui.text(ctx,fmt.tprintf("Record %d · %s",i+1,record.pointer))
        if record.kind=="outstanding" {
            row(ctx); ui.text(ctx,fmt.tprintf("%d bytes · alignment %d · %s · %s",record.size,record.alignment,record.mode,record.err))
        }
    }
}

tracking_warning_source :: proc(v:^Cleanup_Review_View,w:e.Memory_Warning)->e.Source_Location {
    if w.kind==.Unreleased && w.allocation>=0 { return v.index.allocations[w.allocation].site.source }
    return w.site.source
}

tracking_count :: proc(o:^Tracking_Overlay,groups:[]int)->int {
    count:=0; for group in groups { count+=len(o.groups[group].records) }; return count
}
tracking_site_note :: proc(a:^Editor,source:e.Source_Location,show_absence:bool) {
    state:=&a.cleanup_review.tracking; o:=state.overlay
    if o==nil { return }
    ctx:=&a.ui; groups:=o.by_site[source]
    if len(groups)==0 && show_absence {
        row(ctx,44); ui.text(ctx,fmt.tprintf("Run %s has no matched record here. Execution coverage is unknown.",o.snapshot.run))
    }
    for group in groups {
        g:=&o.groups[group]; r:=o.snapshot.records[g.records[0]]
        row(ctx); ui.heading(ctx,fmt.tprintf("Run %s · %s (%d)",o.snapshot.run,tracking_kind(r.kind),len(g.records)))
        row(ctx,44); ui.text(ctx,g.comparison)
        row(ctx); if button(ctx,fmt.tprintf("Inspect runtime records (%d)",group+1)) {
            state.selected=group; state.panel=true; state.page=group/TRACKING_PAGE; state.record_page=0
        }
    }
}

// Project the same physical sites used by Open procedure onto their smallest
// enclosing nodes. Source-projected node IDs belong to this catalog generation.
tracking_node_groups :: proc(a:^Editor,g:^e.Graph,node:e.Id)->[]int {
    v:=&a.cleanup_review; o:=v.tracking.overlay
    if o==nil || a.catalog!=v.catalog || v.tests!=a.include_tests || !a.viewing || a.view_mode!=.VisualCode || g!=&a.view || a.body_entry_key=="" { return nil }
    groups:=o.by_procedure[a.body_source]; if len(groups)==0 { return nil }
    nodes,ok:=o.graph_nodes[a.body_source]
    if !ok {
        context.allocator=mem.dynamic_arena_allocator(o.arena)
        nodes=make(type_of(nodes))
        for group in groups {
            if id:=cleanup_source_node(g,o.groups[group].site.source); id!=0 {
                list:=nodes[id]; append(&list,group); nodes[id]=list
            }
        }
        o.graph_nodes[a.body_source]=nodes
    }
    matches:=nodes[node]
    return matches[:]
}
tracking_graph_inspector :: proc(a:^Editor) {
    tracking_site_inspector(a,tracking_node_groups(a,current_graph(a),a.selected))
}
tracking_site_inspector :: proc(a:^Editor,groups:[]int) {
    if len(groups)==0 { return }
    o:=a.cleanup_review.tracking.overlay; ctx:=&a.ui
    row(ctx); ui.heading(ctx,fmt.tprintf("Runtime · %s · %s",o.snapshot.run,o.snapshot.tracker))
    row(ctx); ui.text(ctx,o.snapshot.checkpoint)
    for group in groups {
        g:=o.groups[group]; r:=o.snapshot.records[g.records[0]]
        row(ctx); ui.label(ctx,fmt.tprintf("%s (%d)",tracking_kind(r.kind),len(g.records)))
        row(ctx,42); ui.text(ctx,g.comparison)
        row(ctx); if button(ctx,fmt.tprintf("Show run records (%d)",group+1)) {
            state:=&a.cleanup_review.tracking; state.panel=true; state.selected=group; state.page=group/TRACKING_PAGE; state.record_page=0
            a.tabs.request={kind=.MemoryOverview}
        }
    }
}
