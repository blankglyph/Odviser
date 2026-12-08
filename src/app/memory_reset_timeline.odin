package main

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// The reset timeline reads one arena reset as time: what was allocated
// before it (spans ending at the cut), what still points into the arena when
// it runs or is kept in a field (lines crossing the cut), and what is read or
// handed to unknown code afterwards (marks past the cut). Within the reset's
// procedure the order is the statement order; sites in other procedures keep
// the order of the search that found them.
RESET_ROW_HEIGHT :: 40
RESET_HEADING_HEIGHT :: 26
RESET_AXIS_HEIGHT :: 38

reset_timeline_before :: proc(kind:e.Cleanup_Kind) -> bool {
    #partial switch kind {
    case .Later_Read,.Caller_Read,.Unknown_Call,.Caller_Unknown_Call: return false
    }
    return true
}
reset_timeline_operation :: proc(reset:e.Cleanup_Reset) -> string {
    if reset.scoped { return "Temp region ends" }
    if strings.contains(reset.site.text,"_destroy(") { return "Arena destroyed" }
    return "Arena reset"
}
// What a row's line means, for the reader and for tests.
reset_timeline_note :: proc(kind:e.Cleanup_Kind) -> string {
    switch kind {
    case .Allocation: return "freed by this reset"
    case .Prior_Allocation: return "allocated by an earlier call, freed by this reset"
    case .At_Reset,.Caller_Binding: return "binding can retain an address into retired storage"
    case .External_Store,.Prior_Store: return "field can retain a stale address after the reset"
    case .Later_Read,.Caller_Read: return "may read released memory"
    case .Unknown_Call,.Caller_Unknown_Call: return "handed to code with unknown effects"
    }
    return ""
}

// The last earlier reset of the same arena in the same procedure, or -1:
// the start of the lifetime this reset ends.
reset_timeline_previous :: proc(idx:^e.Cleanup_Index,reset:e.Cleanup_Reset) -> int {
    storage:=e.allocator_storage(idx,reset.arena); best:= -1
    for r,i in idx.resets {
        if r.site.entry!=reset.site.entry || r.site.order>=reset.site.order || r.arena==0 || e.allocator_storage(idx,r.arena)!=storage { continue }
        if best<0 || r.site.order>idx.resets[best].site.order { best=i }
    }
    return best
}
cleanup_section_filter :: proc(a:^Editor) {
    v:=&a.cleanup_review
    section:=memory_filter_choice(a,v.overview_section,.Reset_Results,int(v.section))
    set_cleanup_section(v,Cleanup_Section(section))
}

set_cleanup_section :: proc(v:^Cleanup_Review_View,section:Cleanup_Section) {
    if v.section==section { return }
    v.section=section; v.finding= -1; v.reset_scroll=true
}


Reset_Timeline_Row :: struct {
    kind:e.Cleanup_Kind,
    finding:int, // -1 for a group heading
    title,detail:string,
    rank:f32,
}
Reset_Timeline :: struct {
    rows:[dynamic]Reset_Timeline_Row,
    headings:int,
    start,cut_title:string,
    label_extent,chart_extent:i32,
    scale:f32,
}

build_reset_timeline :: proc(a:^Editor,reset:e.Cleanup_Reset) -> Reset_Timeline {
    v:=&a.cleanup_review
    context.allocator=mem.dynamic_arena_allocator(&v.result_arena)
    // Rank the sites on each side of the cut in execution order.
    before:=make([dynamic]int,context.temp_allocator); after:=make([dynamic]int,context.temp_allocator)
    for finding,i in v.result.items {
        if v.section!=.All && v.section!=cleanup_section(finding.kind) { continue }
        if reset_timeline_before(finding.kind) { append(&before,i) } else { append(&after,i) }
    }
    order :: proc(list:[]int,items:[]e.Cleanup_Finding) {
        context.user_ptr=raw_data(items)
        slice.sort_by(list,proc(x,y:int)->bool {
            items:=([^]e.Cleanup_Finding)(context.user_ptr)
            a,b:=items[x].site,items[y].site
            if a.entry!=b.entry { return a.entry<b.entry }
            if a.order!=b.order { return a.order<b.order }
            return x<y
        })
    }
    order(before[:],v.result.items[:]); order(after[:],v.result.items[:])
    // Sites in the reset's own procedure first, in statement order.
    stable_local :: proc(list:^[dynamic]int,items:[]e.Cleanup_Finding,entry:int) {
        local:=make([dynamic]int,context.temp_allocator); other:=make([dynamic]int,context.temp_allocator)
        for i in list { if items[i].site.entry==entry { append(&local,i) } else { append(&other,i) } }
        clear(list); append(list,..local[:]); append(list,..other[:])
    }
    stable_local(&before,v.result.items[:],reset.site.entry); stable_local(&after,v.result.items[:],reset.site.entry)
    rank:=make([]f32,len(v.result.items),context.temp_allocator)
    for i,k in before { rank[i]=(f32(k)+0.5)/f32(len(before)) }
    for i,k in after { rank[i]=(f32(k)+0.5)/f32(len(after)) }

    timeline:Reset_Timeline
    procedure:=&a.catalog.entries[reset.site.entry]
    timeline.start="Earlier reset or allocator creation"
    if reset.scoped && reset.since>0 { timeline.start=fmt.aprintf("Temp region begins in %s",procedure.name) }
    else if previous:=reset_timeline_previous(&v.index,reset); previous>=0 {
        timeline.start=fmt.aprintf("Previous reset  ·  %s:%d",procedure.name,v.index.resets[previous].site.source.line)
    }
    timeline.cut_title=fmt.aprintf("%s  ·  %s:%d",reset_timeline_operation(reset),procedure.name,reset.site.source.line)

    // Share a row between loop visits to the same site.
    Row_Key :: struct { kind:e.Cleanup_Kind, entry:int, source:e.Source_Location, label:string }
    visits:=make(map[Row_Key]int,context.temp_allocator)
    for finding in v.result.items { visits[{finding.kind,finding.site.entry,finding.site.source,finding.site.label}]+=1 }
    drawn:=make(map[Row_Key]bool,context.temp_allocator)
    groups:=[?]e.Cleanup_Kind{.At_Reset,.Caller_Binding,.External_Store,.Prior_Store,.Later_Read,.Caller_Read,.Unknown_Call,.Caller_Unknown_Call,.Allocation,.Prior_Allocation}
    #assert(len(groups)==len(e.Cleanup_Kind))
    for kind in groups {
        if v.section!=.All && v.section!=cleanup_section(kind) { continue }
        new_group:=true
        for finding,i in v.result.items {
            if finding.kind!=kind { continue }
            key:=Row_Key{kind,finding.site.entry,finding.site.source,finding.site.label}
            if drawn[key] { continue }
            drawn[key]=true
            if new_group {
                append(&timeline.rows,Reset_Timeline_Row{kind,-1,cleanup_kind_title(kind),reset_timeline_note(kind),0})
                timeline.headings+=1
                new_group=false
            }
            site:=finding.site
            title:=site.label
            if site.deferred { title=fmt.aprintf("%s   (deferred)",title) }
            place:=memory_site_place(a,site)
            if count:=visits[key]; count>1 {
                item:=&a.catalog.entries[site.entry]
                place=fmt.tprintf("%s.%s   ·   %s:%d   ·   %d loop visits",item.package_name,item.name,filepath.base(site.source.file),site.source.line,count)
            }
            if site.entry!=reset.site.entry || site.guard!=e.GUARD_TRUE || reset.site.guard!=e.GUARD_TRUE { place=fmt.tprintf("%s   ·   possible",place) }
            append(&timeline.rows,Reset_Timeline_Row{kind,i,title,strings.clone(place),rank[i]})
        }
    }
    return timeline
}

RESET_BEFORE_PERCENT :: 58
RESET_CHART_MARGIN :: 8

measure_reset_timeline :: proc(ctx:^ui.Context,timeline:^Reset_Timeline) {
    scale:=gfx.display_scale()
    if timeline.label_extent>0 && timeline.scale==scale { return }
    timeline.scale=scale
    padding:=2*ctx.style.padding
    before_width:=max(ctx.text_width(ctx.style.font,timeline.start),ctx.text_width(ctx.style.font,"Before the reset"))
    after_width:=max(ctx.text_width(ctx.style.font,timeline.cut_title),ctx.text_width(ctx.style.font,"After the reset"))
    timeline.chart_extent=max(360,2*RESET_CHART_MARGIN+
        max((before_width+padding+8)*100/RESET_BEFORE_PERCENT+1,(after_width+padding+8)*100/(100-RESET_BEFORE_PERCENT)+1))
    timeline.label_extent=padding
    for item in timeline.rows {
        timeline.label_extent=max(timeline.label_extent,ctx.text_width(ctx.style.font,item.title)+padding)
        if item.finding<0 {
            timeline.chart_extent=max(timeline.chart_extent,ctx.text_width(ctx.style.font,item.detail)+padding+2*RESET_CHART_MARGIN)
        } else {
            timeline.label_extent=max(timeline.label_extent,ctx.text_width(ctx.style.font,item.detail)+padding)
        }
    }
}

clamp_reset_label_width :: proc(width,space:i32) -> i32 {
    return clamp(width,min(140,space/3),space-min(180,space/3))
}

reset_timeline_columns :: proc(body:ui.Rect,padding,requested_width:i32) -> (labels,boundary,chart:ui.Rect) {
    available:=max(0,body.w-2*padding)
    gap:=min(ui.SPLITTER_WIDTH,available)
    space:=available-gap
    width:=requested_width
    if width==0 { width=clamp(available*32/100,200,420) }
    width=clamp_reset_label_width(width,space)
    labels={body.x+padding,body.y,width,body.h}
    boundary={labels.x+width,body.y,gap,body.h}
    chart={boundary.x+gap,body.y,space-width,body.h}
    return
}

reset_timeline_viewport :: proc(ctx:^ui.Context,bounds:ui.Rect,height,width:i32,timeline:^Reset_Timeline) -> (viewport,labels,boundary,chart:ui.Rect) {
    padding:=ctx.style.padding
    extent:=ui.Vec2{0,height+2*padding}
    viewport=bounds
    body:=ui.scrollable_body(bounds,extent,ctx.style.scrollbar_size)
    labels,boundary,chart=reset_timeline_columns(body,padding,width)
    if timeline.label_extent>labels.w || timeline.chart_extent>chart.w {
        viewport.h=max(0,bounds.h-ctx.style.scrollbar_size)
        body=ui.scrollable_body(viewport,extent,ctx.style.scrollbar_size)
        labels,boundary,chart=reset_timeline_columns(body,padding,width)
    }
    return
}

reset_timeline_resize :: proc(a:^Editor,labels,boundary,chart:ui.Rect,label_extent:i32) -> bool {
    ctx:=&a.ui
    drag_id:=ui.get_id(ctx,"Reset timeline divider")
    fit_id:=ui.get_id(ctx,"Fit reset timeline labels")
    if a.popup!=.None {
        if ctx.active==drag_id || ctx.active==fit_id { ctx.active=0 }
        return false
    }
    space:=labels.w+chart.w
    if ui.pressed_over(ctx,boundary) {
        ui.set_focus(ctx,0)
        if ctx.left_clicks==2 {
            // Own the rest of the gesture so release cannot drag the new divider.
            ctx.active=fit_id
            width:=clamp_reset_label_width(label_extent,space)
            if width!=a.reset_label_width {
                a.reset_label_width=width
                a.persistence.workspace_dirty=true
            }
            a.cleanup_review.reset_horizontal_scroll.x=0
        } else {
            ctx.active=drag_id
            a.reset_label_grab=ctx.press_point.x-boundary.x
        }
    }
    captured:=ctx.active==drag_id || ctx.active==fit_id
    a.reset_timeline_resize_cursor=ui.hot(ctx,boundary) || captured
    if ctx.active==drag_id && (.LEFT in ctx.mouse_down_bits || .LEFT in ctx.mouse_released_bits) {
        mouse:=ctx.release_point.x if .LEFT in ctx.mouse_released_bits else ctx.mouse_pos.x
        width:=clamp_reset_label_width(mouse-labels.x-a.reset_label_grab,space)
        if width!=labels.w {
            a.reset_label_width=width
            a.persistence.workspace_dirty=true
        }
    }
    return captured
}

reset_timeline_scroll :: proc(a:^Editor,bounds,labels,chart:ui.Rect,timeline:^Reset_Timeline,dragging:bool) {
    ctx:=&a.ui; offsets:=&a.cleanup_review.reset_horizontal_scroll
    limits:=ui.Vec2{max(0,timeline.label_extent-labels.w),max(0,timeline.chart_extent-chart.w)}
    if a.popup==.None && !dragging && ui.hot(ctx,bounds) && ctx.scrollbar.id==0 {
        delta:=ctx.wheel.x
        ctx.wheel.x=0
        over_scrollbar:=ctx.mouse_pos.y>=labels.y+labels.h && limits!={}
        if delta==0 && (.SHIFT in ctx.key_down_bits || over_scrollbar) {
            delta=ctx.wheel.y; ctx.wheel.y=0
        }
        if delta!=0 {
            side:=0 if ctx.mouse_pos.x<chart.x else 1
            if limits[side]==0 { side=1-side }
            offsets[side]+=delta
        }
    }
    for pane,side in ([2]ui.Rect{labels,chart}) {
        offsets[side]=clamp(offsets[side],0,limits[side])
        if limits[side]==0 || pane.w<=0 || pane.h>=bounds.h { continue }
        track:=ui.Rect{pane.x,pane.y+pane.h,pane.w,bounds.h-pane.h}
        ui.push_id(ctx,side)
        ui.scrollbar(ctx,track,0,pane.w+limits[side],&offsets[side])
        ui.pop_id(ctx)
    }
}

cleanup_reset_timeline :: proc(a:^Editor,reset:e.Cleanup_Reset) {
    ctx:=&a.ui; v:=&a.cleanup_review
    sites:=ui.get_container(ctx,"Sites")
    if v.reset_scroll { sites.scroll={}; v.reset_horizontal_scroll={}; v.reset_scroll=false }
    timeline:=&v.reset_timelines[v.section]
    if len(timeline.rows)==0 { timeline^=build_reset_timeline(a,reset) }
    if len(timeline.rows)==0 { row(ctx); ui.text(ctx,"No matching sites in this group."); return }
    measure_reset_timeline(ctx,timeline)

    row(ctx,-1); bounds:=ui.layout_next(ctx)
    height:=i32(RESET_AXIS_HEIGHT)+i32(timeline.headings)*RESET_HEADING_HEIGHT+
        i32(len(timeline.rows)-timeline.headings)*RESET_ROW_HEIGHT+i32(len(timeline.rows))*ctx.style.spacing
    viewport,labels,boundary,chart:=reset_timeline_viewport(ctx,bounds,height,a.reset_label_width,timeline)
    previous_width:=a.reset_label_width
    dragging:=reset_timeline_resize(a,labels,boundary,chart,timeline.label_extent)
    if a.reset_label_width!=previous_width {
        viewport,labels,boundary,chart=reset_timeline_viewport(ctx,bounds,height,a.reset_label_width,timeline)
    }
    reset_timeline_scroll(a,bounds,labels,chart,timeline,dragging)

    sites.content_size={0,height}
    ui.layout_set_next(ctx,viewport,false); ui.begin_panel(ctx,"Sites")
    defer ui.end_panel(ctx)
    label_x:=labels.x-v.reset_horizontal_scroll.x
    label_extent:=max(labels.w,timeline.label_extent)
    plot_x0:=chart.x+RESET_CHART_MARGIN-v.reset_horizontal_scroll.y
    plot_x1:=plot_x0+max(chart.w,timeline.chart_extent)-2*RESET_CHART_MARGIN
    cut:=plot_x0+(plot_x1-plot_x0)*RESET_BEFORE_PERCENT/100

    row(ctx,RESET_AXIS_HEIGHT); axis:=ui.layout_next(ctx)
    ui.push_clip_rect(ctx,chart)
    ui.draw_rect(ctx,{plot_x0,axis.y+axis.h-1,plot_x1-plot_x0,1},MEMORY_GRID_BORDER)
    ui.draw_control_text(ctx,timeline.start,{plot_x0,axis.y,cut-plot_x0-8,18},.SECONDARY_TEXT)
    ui.draw_control_text(ctx,"Before the reset",{plot_x0,axis.y+18,cut-plot_x0-8,18},.TITLE_TEXT)
    ui.draw_control_text(ctx,timeline.cut_title,{cut+8,axis.y,plot_x1-cut-8,18},.SECONDARY_TEXT)
    ui.draw_control_text(ctx,"After the reset",{cut+8,axis.y+18,plot_x1-cut-8,18},.TITLE_TEXT)
    ui.pop_clip_rect(ctx)

    previous_was_site:=false
    for item in timeline.rows {
        heading:=item.finding<0
        row(ctx,RESET_HEADING_HEIGHT if heading else RESET_ROW_HEIGHT); r:=ui.layout_next(ctx)
        if previous_was_site {
            width,color:=labels.w,MEMORY_GRID_BORDER
            if heading { width=chart.x+chart.w-labels.x; color=ctx.style.colors[.BORDER] }
            ui.draw_rect(ctx,{labels.x,r.y-1,width,1},color)
        }
        previous_was_site=!heading
        if ui.intersection(ui.clip(ctx),r).h<=0 { continue }
        if !heading {
            ui_id(ctx,item.finding+1); id:=ui.get_id(ctx,"reset row"); ui.pop_id(ctx)
            if !dragging && ui.button_pressed(ctx,id,r) { v.finding=item.finding }
            ui.list_row_background(ctx,r,item.finding==v.finding,ctx.focus_id==id)
        }

        ui.push_clip_rect(ctx,labels)
        if heading { ui.draw_control_text(ctx,item.title,{label_x,r.y+4,label_extent,r.h-4},.TITLE_TEXT) }
        else {
            ui.draw_control_text(ctx,item.title,{label_x,r.y,label_extent,20},.TEXT)
            ui.draw_control_text(ctx,item.detail,{label_x,r.y+20,label_extent,20},.SECONDARY_TEXT)
        }
        ui.pop_clip_rect(ctx)
        ui.push_clip_rect(ctx,chart)
        if heading { ui.draw_control_text(ctx,item.detail,{plot_x0,r.y+4,plot_x1-plot_x0,r.h-4},.SECONDARY_TEXT) }
        else { draw_reset_timeline_span(ctx,item,plot_x0,cut,plot_x1,r.y+r.h/2) }
        ui.pop_clip_rect(ctx)
    }
    // Draw the cut above the group rules and the splitter in its own gutter.
    bottom:=ui.get_layout(ctx).body.y+ui.get_layout(ctx).next_row
    ui.push_clip_rect(ctx,chart)
    ui.draw_rect(ctx,{cut-1,axis.y,3,max(0,bottom-axis.y)},MEMORY_END)
    ui.pop_clip_rect(ctx)
    ui.draw_splitter(ctx,{boundary,true},a.reset_timeline_resize_cursor,dragging)
}

draw_reset_timeline_span :: proc(ctx:^ui.Context,item:Reset_Timeline_Row,plot_x0,cut,plot_x1,y:i32) {
    r:=item.rank
    x:=plot_x0+14+i32(f32(cut-plot_x0-28)*r) if reset_timeline_before(item.kind) else cut+14+i32(f32(plot_x1-cut-28)*r)
    dashed :: proc(ctx:^ui.Context,x0,x1,y:i32,color:ui.Color) {
        clip:=ui.clip(ctx)
        first:=x0+max(0,clip.x-x0)/12*12
        for x:=first;x<min(x1,clip.x+clip.w);x+=12 { ui.draw_rect(ctx,{x,y-1,min(7,x1-x),3},color) }
    }
    switch item.kind {
    case .Allocation:
        ui.draw_rect(ctx,{x,y-3,cut-x,6},MEMORY_LIVE)
        memory_mark(ctx,.Start,x,y); memory_mark(ctx,.End,cut,y)
    case .Prior_Allocation:
        dashed(ctx,plot_x0,x,y,MEMORY_LIVE)
        ui.draw_rect(ctx,{x,y-3,cut-x,6},MEMORY_LIVE)
        memory_mark(ctx,.Existing,x,y); memory_mark(ctx,.End,cut,y)
    case .At_Reset,.Caller_Binding:
        ui.draw_rect(ctx,{x,y-1,cut-x,3},MEMORY_EXISTING)
        dashed(ctx,cut,plot_x1-8,y,MEMORY_UNCERTAIN)
        memory_mark(ctx,.Reference,x,y); memory_mark(ctx,.OpenEnd,plot_x1-6,y,MEMORY_UNCERTAIN)
    case .External_Store,.Prior_Store:
        ui.draw_rect(ctx,{x,y-2,cut-x,4},MEMORY_EXISTING)
        dashed(ctx,cut,plot_x1-8,y,MEMORY_END)
        ui.draw_surface(ctx,{x-5,y-5,10,10},MEMORY_EXISTING,5)
        memory_mark(ctx,.OpenEnd,plot_x1-6,y,MEMORY_END)
    case .Later_Read,.Caller_Read:
        dashed(ctx,cut,x,y,MEMORY_UNCERTAIN)
        memory_mark(ctx,.Warning,x,y)
    case .Unknown_Call,.Caller_Unknown_Call:
        dashed(ctx,cut,x,y,MEMORY_UNCERTAIN)
        memory_mark(ctx,.PossibleWarning,x,y)
    }
}
