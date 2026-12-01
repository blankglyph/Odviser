package main

import "core:fmt"
import "core:path/filepath"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

HANDOFF_STAGE_TITLE := [e.Handoff_Stage]string{
    .Prepare="Sender", .Sent="Queue", .Failed="Send failed", .Received="Consumer", .Discard="Discard or cleanup", .Shutdown="Shutdown",
}
HANDOFF_STAGE_ACTION := [e.Handoff_Stage]string{
    .Prepare="Prepare payload", .Sent="Send succeeded", .Failed="Sender keeps responsibility",
    .Received="Receive succeeded", .Discard="Receiver handles payload", .Shutdown="Drain and close",
}
HANDOFF_KIND_TITLE := [e.Handoff_Kind]string{
    .Worker="Worker routine",.Store="Store in consumer state",
    .Send="Queue takes payload",.Receive="Receiver takes payload",.Release="Payload cleanup",.Return="Return to caller",
    .Move="Transfer existing storage",.Copy="Independent copy",.Borrow="Borrowed scratch",.Scratch_End="Scratch lifetime ends",
    .Close="Close channel",.Destroy="Destroy channel storage",.Join="Wait for worker",.Unresolved="Unresolved",
}

memory_handoff_route :: proc(v:^Cleanup_Review_View)->^e.Handoff_Route {
    if v.handoff_route<0 || v.handoff_route>=len(v.index.handoffs) { return nil }
    return &v.index.handoffs[v.handoff_route]
}
memory_handoff_select :: proc(v:^Cleanup_Review_View,route:int,stage:e.Handoff_Stage) {
    v.handoff_route=route; v.handoff_stage=stage; v.handoff_row= -1
    if item:=memory_handoff_route(v); item!=nil {
        for tr,i in item.transitions { if tr.stage==stage { v.handoff_row=i; break } }
    }
}
memory_handoff_panel :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Ownership handoffs",rect) { return }; defer ui.end_window(ctx)
    memory_page_tabs(a)
    route:=memory_handoff_route(v)
    if route==nil { row(ctx,42); ui.text(ctx,"No channel sends or receives were indexed in this project scope."); return }
    ui.layout_row(ctx,[]i32{-150,140},28)
    ui.heading(ctx,fmt.tprintf("%s   ·   %s",route.channel,route.element) if route.element!="" else route.channel)
    if button(ctx,"Choose channel") { v.choosing_channel=!v.choosing_channel }
    if v.choosing_channel {
        row(ctx,26)
        _=ui.textbox_raw(ctx,v.channel_filter.bytes[:],&v.channel_filter.length,ui.get_id(ctx,"Find channel"),ui.layout_next(ctx),"Filter by channel or payload type",leading_icon=.SEARCH)
        row(ctx,-1); ui.begin_panel(ctx,"Channel selection"); defer ui.end_panel(ctx)
        hits:=0
        for &item,i in v.index.handoffs {
            if q:=text_get(&v.channel_filter); q!="" && !e.fuzzy_match(q,fmt.tprintf("%s %s",item.channel,item.element)) { continue }
            hits+=1
            if memory_overview_row(a,item.channel,item.element,i,v.handoff_route==i) {
                memory_handoff_select(v,i,.Prepare); v.choosing_channel=false
            }
        }
        if hits==0 { row(ctx); ui.text(ctx,"No matching channels.") }
        return
    }
    row(ctx,34); ui.text(ctx,"Each channel field groups uses of its declaration across possible receiver instances. Select a stage to inspect the source.")
    for related in route.related {
        row(ctx,24)
        if button(ctx,fmt.tprintf("Same worker · %s",v.index.handoffs[related].channel)) {
            memory_handoff_select(v,related,.Prepare); return
        }
    }
    row(ctx,-1); ui.begin_panel(ctx,"Handoff graph"); defer ui.end_panel(ctx)
    width:=max(570,ui.get_layout(ctx).body.w)
    ui.layout_row(ctx,[]i32{width},191); area:=ui.layout_next(ctx)
    gap:i32=30; w:=(area.w-2*gap-8)/3
    cells:[e.Handoff_Stage]ui.Rect
    order:=[6]e.Handoff_Stage{.Prepare,.Sent,.Received,.Failed,.Shutdown,.Discard}
    counts,unresolved:[e.Handoff_Stage]int
    actors:[e.Handoff_Stage]string
    for tr in route.transitions {
        counts[tr.stage]+=1
        if tr.kind==.Unresolved { unresolved[tr.stage]+=1 }
        name:=a.catalog.entries[tr.site.entry].name
        if tr.kind==.Send { actors[.Prepare]=name; actors[.Sent]=route.channel }
        if tr.kind==.Receive && actors[.Received]=="" || tr.stage==.Received && (tr.kind==.Worker || tr.kind==.Store) { actors[.Received]=name }
        if tr.kind==.Release && actors[tr.stage]=="" { actors[tr.stage]=name }
        if tr.stage==.Shutdown && tr.kind==.Close { actors[.Shutdown]=name }
    }
    for stage,i in order { cells[stage]={area.x+4+i32(i%3)*(w+gap),area.y+6+i32(i/3)*105,w,77} }
    links:=[5][2]e.Handoff_Stage{{.Prepare,.Sent},{.Sent,.Received},{.Prepare,.Failed},{.Sent,.Shutdown},{.Received,.Discard}}
    for pair in links {
        left,right:=cells[pair[0]],cells[pair[1]]
        vertical:=left.y!=right.y
        start:=[2]f32{f32(left.x+left.w),f32(left.y+left.h/2)}
        end:=[2]f32{f32(right.x),f32(right.y+right.h/2)}
        if vertical {
            start={f32(left.x+left.w/2),f32(left.y+left.h)}
            end={f32(right.x+right.w/2),f32(right.y)}
        }
        open:=counts[pair[1]]==unresolved[pair[1]]
        tint:=MEMORY_UNCERTAIN if open else ctx.style.colors[.ACCENT]
        ui.draw_wire(ctx,start,end,2,tint,dashed=open)
        for side in ([?]f32{-1,1}) {
            tail:=[2]f32{end.x-7,end.y+side*4}
            if vertical { tail={end.x+side*4,end.y-7} }
            ui.draw_wire(ctx,tail,end,2,tint)
        }
    }
    for stage in order {
        r:=cells[stage]
        if ui.button_pressed(ctx,ui.get_id(ctx,uintptr(int(stage)+1)),r) { memory_handoff_select(v,v.handoff_route,stage) }
        resolved:=counts[stage]-unresolved[stage]
        summary:=memory_count(resolved,"source transition","source transitions")
        if unresolved[stage]>0 { summary=fmt.tprintf("%d traced · %d unresolved",resolved,unresolved[stage]) }
        tint:=MEMORY_UNCERTAIN if resolved==0 else MEMORY_EXISTING
        memory_map_card(ctx,r,HANDOFF_STAGE_TITLE[stage],HANDOFF_STAGE_ACTION[stage],summary,tint,v.handoff_stage==stage,ui.hot(ctx,r),false)
        if actor:=actors[stage]; actor!="" {
            ui.draw_control_text(ctx,fit_text(actor,f32(r.w-18),14),{r.x+6,r.y+55,r.w-10,18},.SECONDARY_TEXT)
        }
    }
}
memory_handoff_details :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Handoff transitions",rect) { return }; defer ui.end_window(ctx)
    route:=memory_handoff_route(v); if route==nil { return }
    row(ctx); ui.heading(ctx,fmt.tprintf("%s   /   %s",route.channel,HANDOFF_STAGE_TITLE[v.handoff_stage]))
    row(ctx,-1); ui.begin_panel(ctx,fmt.tprintf("Handoff evidence %d %d",v.handoff_route,int(v.handoff_stage))); defer ui.end_panel(ctx)
    for tr,i in route.transitions {
        if tr.stage!=v.handoff_stage { continue }
        title:=fmt.tprintf("%s   ·   %s",HANDOFF_KIND_TITLE[tr.kind],tr.site.text)
        loc:=tr.site.source
        place:=fmt.tprintf("%s   ·   %s:%d",a.catalog.entries[tr.site.entry].name,filepath.base(loc.file),loc.line)
        if memory_overview_row(a,title,place,i,v.handoff_row==i) { v.handoff_row=i }
    }
}
memory_handoff_inspector :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; route:=memory_handoff_route(v)
    if route==nil || v.handoff_row<0 || v.handoff_row>=len(route.transitions) { row(ctx); ui.text(ctx,"Select a transition to inspect its source."); return }
    tr:=route.transitions[v.handoff_row]
    row(ctx); ui.heading(ctx,HANDOFF_KIND_TITLE[tr.kind])
    row(ctx,68); ui.text(ctx,tr.detail)
    for site,i in ([2]e.Cleanup_Site{tr.site,tr.support}) {
        if site.source.file=="" || i>0 && site.source==tr.site.source { continue }
        ui.push_id(ctx,i)
        row(ctx); ui.caption(ctx,"Supporting statement" if i>0 else "Last known source" if tr.kind==.Unresolved else "Transition source")
        row(ctx); ui.label(ctx,a.catalog.entries[site.entry].name)
        source_location_preview(a,site.source)
        row(ctx,38); ui.text(ctx,short_text(site.text,400))
        memory_site_buttons(a,site,"Open source","Open procedure in Visual Code",follow_path=false)
        ui.pop_id(ctx)
    }
}

