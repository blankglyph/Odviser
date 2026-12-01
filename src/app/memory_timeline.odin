package main

import "core:fmt"
import "core:slice"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

MEMORY_STEP_MIN_WIDTH :: 112
MEMORY_LANE_HEIGHT :: 36
MEMORY_GRID_BORDER :: ui.Color{51,67,76,255}
MEMORY_LANE_BACKGROUND :: ui.Color{23,32,39,255}
MEMORY_CURSOR_BACKGROUND :: ui.Color{32,55,61,255}
MEMORY_LIVE :: ui.Color{111,213,181,255}
MEMORY_EXISTING :: ui.Color{179,174,228,255}
MEMORY_UNCERTAIN :: ui.Color{236,190,116,255}
MEMORY_END :: ui.Color{241,153,139,255}

Memory_Timeline :: struct {
    clip:ui.Rect,
    origin:i32,
    width,steps,first,past_last:int,
}

memory_step_cell :: proc(grid:Memory_Timeline,row:ui.Rect,at:int) -> ui.Rect {
    left:=i32(at*grid.width/grid.steps)
    right:=i32((at+1)*grid.width/grid.steps)
    return {grid.origin+left,row.y,right-left,row.h}
}

Memory_Mark :: enum { Start, Existing, Reference, End, Uncertain, OpenEnd, Warning, PossibleWarning }

memory_mark :: proc(ctx:^ui.Context,mark:Memory_Mark,x,y:i32,color:=MEMORY_LIVE) {
    switch mark {
    case .Start:
        ui.draw_surface(ctx,{x-5,y-5,10,10},color,2)
    case .Existing:
        ui.draw_rect(ctx,{x-4,y-6,2,12},MEMORY_EXISTING)
        ui.draw_rect(ctx,{x-4,y-6,8,2},MEMORY_EXISTING)
        ui.draw_rect(ctx,{x-4,y+4,8,2},MEMORY_EXISTING)
    case .Reference:
        box:=ui.Rect{x-4,y-4,9,9}
        ui.draw_rect(ctx,box,ctx.style.colors[.BASE])
        ui.draw_box(ctx,box,ctx.style.colors[.TITLE_TEXT])
    case .End:
        ui.draw_surface(ctx,{x-3,y-7,6,14},MEMORY_END,2)
    case .Uncertain:
        for i in -1..=1 { ui.draw_rect(ctx,{x+i32(i)*6-2,y-2,4,4},MEMORY_UNCERTAIN) }
    case .OpenEnd:
        ui.draw_rect(ctx,{x-4,y-5,2,3},color)
        ui.draw_rect(ctx,{x-2,y-3,2,3},color)
        ui.draw_rect(ctx,{x,y-1,2,3},color)
        ui.draw_rect(ctx,{x-2,y+1,2,3},color)
        ui.draw_rect(ctx,{x-4,y+3,2,3},color)
    case .Warning,.PossibleWarning:
        tint:=MEMORY_UNCERTAIN if mark==.PossibleWarning else MEMORY_END
        ui.draw_surface(ctx,{x-6,y-7,12,14},tint,3)
        ink:=ctx.style.colors[.BASE]
        ui.draw_rect(ctx,{x-1,y-4,2,6},ink)
        ui.draw_rect(ctx,{x-1,y+3,2,2},ink)
    }
}

memory_legend :: proc(ctx:^ui.Context,rect:ui.Rect,draw:bool) -> i32 {
    names:=[Memory_Mark]string{
        .Start="Starts", .Existing="Existing storage", .Reference="Reference",
        .End="Ends", .Uncertain="Uncertain", .OpenEnd="End not traced",
        .Warning="Use after end", .PossibleWarning="Possible use after end",
    }
    height :: 21
    x,y:=rect.x,rect.y
    for mark in Memory_Mark {
        width:=ctx.text_width(ctx.style.font,names[mark])+27
        if x>rect.x && x+width>rect.x+rect.w { x=rect.x; y+=height }
        if draw {
            memory_mark(ctx,mark,x+8,y+height/2)
            label:=ui.Rect{x+15,y,min(width-15,max(0,rect.x+rect.w-x-15)),height}
            ui.draw_control_text(ctx,names[mark],label,.SECONDARY_TEXT)
        }
        x+=width
    }
    return y-rect.y+height
}

memory_grid_cell :: proc(ctx:^ui.Context,cell:ui.Rect,cursor,selected,header:bool) {
    if cursor {
        fill:=ctx.style.colors[.SELECTION_BG] if header || selected else MEMORY_CURSOR_BACKGROUND
        ui.draw_rect(ctx,cell,fill)
    } else if ui.hot(ctx,cell) { ui.draw_rect(ctx,cell,ctx.style.colors[.BASE_HOVER]) }
    ui.draw_rect(ctx,{cell.x,cell.y,1,cell.h},MEMORY_GRID_BORDER)
    if cursor && (header || selected) {
        ui.draw_box(ctx,cell,ctx.style.colors[.ACCENT])
    } else {
        ui.draw_rect(ctx,{cell.x,cell.y+cell.h-1,cell.w,1},MEMORY_GRID_BORDER)
    }
}

memory_lane_line :: proc(ctx:^ui.Context,grid:Memory_Timeline,rect:ui.Rect,track:e.Memory_Track) {
    if track.first>=grid.steps || track.first<0 { return }
    first:=memory_step_cell(grid,rect,track.first)
    left:=first.x+first.w/2
    color:=MEMORY_LIVE
    if track.incoming {
        left=first.x+8
        color=MEMORY_EXISTING
    }
    last:=memory_step_cell(grid,rect,track.last if track.last>=0 else grid.steps-1)
    right:=last.x+(last.w/2 if track.last>=0 else last.w-8)
    uncertain:=right
    if track.uncertain>=0 && track.uncertain<grid.steps {
        cell:=memory_step_cell(grid,rect,track.uncertain)
        uncertain=clamp(cell.x+cell.w/2,left,max(left,right))
    }
    y:=rect.y+rect.h/2
    ui.draw_rect(ctx,{left,y-3,max(0,uncertain-left),6},color)
    if uncertain<right {
        // Start drawing at the first visible dash, with a stable phase while scrolling.
        first_dash:=uncertain+max(0,(grid.clip.x-uncertain)/12)*12
        for x:=first_dash; x<min(right,grid.clip.x+grid.clip.w); x+=12 {
            ui.draw_rect(ctx,{x,y-2,min(7,right-x),4},MEMORY_UNCERTAIN)
        }
    }
    if track.first==track.last {
        memory_mark(ctx,.Existing if track.incoming else .Start,left-6,y,color)
        memory_mark(ctx,.End,right+6,y)
    } else {
        memory_mark(ctx,.Existing if track.incoming else .Start,left,y,color)
        if track.last>=0 { memory_mark(ctx,.End,right,y) }
        else { memory_mark(ctx,.OpenEnd,right,y,MEMORY_UNCERTAIN if uncertain<right else color) }
    }
}

memory_lane :: proc(a:^Editor,id:int,label_width:i32,grid:Memory_Timeline,indent:=0) {
    v:=&a.memory_view; t:=&v.trace; ctx:=&a.ui
    track:=t.tracks[id]
    row(ctx,MEMORY_LANE_HEIGHT); rect:=ui.layout_next(ctx)
    if ui.intersection(rect,ui.clip(ctx)).h<=0 { return }
    ui_id(ctx,id); defer ui.pop_id(ctx)
    selected:=id==v.track
    label:=ui.Rect{rect.x,rect.y,label_width,rect.h}
    if ui.button_pressed(ctx,ui.get_id(ctx,"name"),label) { v.track=id }
    fill:=MEMORY_LANE_BACKGROUND if id%2==0 else ctx.style.colors[.PANEL_BG]
    ui.draw_rect(ctx,rect,fill)
    ui.draw_rect(ctx,label,ctx.style.colors[.SELECTION_BG] if selected else ctx.style.colors[.WINDOW_BG])
    if selected { ui.draw_rect(ctx,{label.x,label.y,3,label.h},ctx.style.colors[.ACCENT]) }
    ui.draw_rect(ctx,{rect.x,rect.y+rect.h-1,rect.w,1},MEMORY_GRID_BORDER)
    inset:=6+i32(indent)
    detail:=track.origin
    if track.incoming && track.instance==nil { detail="Existing storage" }
    if visit:=t.steps[track.first].iteration_title; visit!="" { detail=visit }
    if x:=track.instance; x!=nil && len(track.family)>1 {
        fate:=memory_fate_title(x.fate)
        detail=fmt.tprintf("%s  ·  %s",detail,fate) if detail!="" else fate
    }
    if id==v.pin { detail=fmt.tprintf("Pinned  ·  %s",detail) if detail!="" else "Pinned" }
    else if memory_lane_on_path(&track) { detail=fmt.tprintf("On the selected path  ·  %s",detail) if detail!="" else "On the selected path" }
    name_rect:=ui.Rect{label.x+inset-ctx.style.padding,label.y+2,max(0,label.w-inset),17}
    if detail=="" { name_rect.y=label.y; name_rect.h=label.h }
    ui.draw_control_text(ctx,fit_text(track.name,f32(name_rect.w-ctx.style.padding-4),16),name_rect,.TITLE_TEXT)
    detail_rect:=ui.Rect{name_rect.x,label.y+18,name_rect.w,16}
    ui.draw_control_text(ctx,fit_text(detail,f32(detail_rect.w-ctx.style.padding-4),16),detail_rect,.SECONDARY_TEXT)

    ui.push_clip_rect(ctx,grid.clip); defer ui.pop_clip_rect(ctx)
    for at in grid.first..<grid.past_last {
        cell:=memory_step_cell(grid,rect,at)
        ui_id(ctx,at)
        if ui.button_pressed(ctx,ui.get_id(ctx,"cell"),cell) { memory_jump(a,at,id) }
        ui.pop_id(ctx)
        memory_grid_cell(ctx,cell,at==v.cursor,selected,false)
    }
    memory_lane_line(ctx,grid,rect,track)
    for at in grid.first..<grid.past_last {
        step:=&t.steps[at]
        cell:=memory_step_cell(grid,rect,at)
        x,y:=cell.x+cell.w/2,cell.y+cell.h/2
        if slice.contains(step.prior_hazards[:],id) {
            memory_mark(ctx,.PossibleWarning,x,y)
        } else if slice.contains(step.hazards[:],id) {
            memory_mark(ctx,.Warning,x,y)
        } else if at>track.first && (track.last<0 || at<track.last) && (step.track==id || slice.contains(step.uses[:],id)) {
            memory_mark(ctx,.Reference,x,y)
        }
    }
}

memory_lane_on_path :: proc(track:^e.Memory_Track) -> bool { return track.instance!=nil && track.instance.focused }
memory_drawer :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.memory_view; t:=&v.trace
    cnt:=ui.get_container(ctx,"Memory lifetimes")
    steps:=len(t.steps)
    padding:=2*ctx.style.padding
    bounds:=widget_rect(rect)
    label_width:=clamp((bounds.w-padding)/4,0,200)
    content_width:=label_width+i32(steps)*MEMORY_STEP_MIN_WIDTH if steps>0 else 0
    cnt.content_size.x=content_width

    // Reveal a navigated step once, then leave manual scrolling independent.
    if steps>0 && v.cursor!=v.last_drawn_cursor {
        body:=ui.scrollable_body(bounds,cnt.content_size+ui.Vec2{padding,padding},ctx.style.scrollbar_size)
        visible:=max(0,body.w-padding-label_width)
        left:=i32(v.cursor)*MEMORY_STEP_MIN_WIDTH
        slack:=max(0,visible-MEMORY_STEP_MIN_WIDTH)
        cnt.scroll.x=clamp(cnt.scroll.x,max(0,left-slack),left)
        v.last_drawn_cursor=v.cursor
    }
    if !panel(ctx,"Memory lifetimes",rect,true) { return }
    defer { ui.end_window(ctx); cnt.content_size.x=content_width }

    layout:=ui.get_layout(ctx)
    layout.body.x=cnt.body.x+ctx.style.padding
    width:=layout.body.w
    if ctx.scroll_target==cnt && ctx.wheel.x==0 && cnt.body.h<bounds.h &&
       (.SHIFT in ctx.key_down_bits || cnt.body.w==bounds.w || ctx.mouse_pos.y>=cnt.body.y+cnt.body.h) {
        ctx.wheel.x+=ctx.wheel.y
        ctx.wheel.y=0
    }

    // Anchor the step controls, legend and column headings above the scrolling lanes.
    x:=layout.body.x; y:=cnt.body.y+ctx.style.padding
    bar:=ui.Rect{x,y,width,26}
    ui.draw_rect(ctx,bar,ctx.style.colors[.CHROME])
    ui.draw_box(ctx,bar,ctx.style.colors[.BORDER])
    if steps==0 {
        ui.layout_set_next(ctx,bar,false); ui.heading(ctx,"Memory lifetimes")
        layout.next_row=bar.h+ctx.style.spacing
        layout.extent.y=layout.next_row
        if t.message!="" { row(ctx,30); ui.text(ctx,t.message) }
        return
    }
    count:=fmt.tprintf("Step %d / %d",v.cursor+1,steps)
    count_width:=ctx.text_width(ctx.style.font,count)+14
    nav_x:=max(bar.x,bar.x+bar.w-count_width-60)
    heading:=ui.Rect{bar.x+1,bar.y+1,max(0,nav_x-bar.x-2),bar.h-2}
    ui.layout_set_next(ctx,heading,false); ui.heading(ctx,"Memory lifetimes")
    ui.layout_set_next(ctx,{nav_x,bar.y+1,28,24},false)
    if ui.action_button(ctx,"<",v.cursor>0) { memory_jump(a,v.cursor-1,0) }
    ui.draw_control_text(ctx,count,{nav_x+29,bar.y,count_width,bar.h},.TEXT,{.ALIGN_CENTER})
    ui.layout_set_next(ctx,{nav_x+30+count_width,bar.y+1,28,24},false)
    if ui.action_button(ctx,">",v.cursor+1<steps) { memory_jump(a,v.cursor+1,0) }

    y+=bar.h+3
    if cnt.body.h>=113 {
        step:=&t.steps[v.cursor]
        summary:=step.label
        if step.iteration_title!="" { summary=fmt.tprintf("%s  ·  %s",summary,step.iteration_title) }
        if v.track>0 && v.track<len(t.tracks) {
            status:=memory_status(t,v.track,v.cursor)
            if slice.contains(step.prior_hazards[:],v.track) { status="Possible use after release on a later iteration" }
            else if slice.contains(step.hazards[:],v.track) { status="Use after release" }
            summary=fmt.tprintf("%s   |   %s: %s",summary,t.tracks[v.track].name,status)
        }
        detail:=ui.Rect{x,y,width,22}
        ui.draw_rect(ctx,detail,ctx.style.colors[.PANEL_BG])
        ui.draw_control_text(ctx,fit_text(summary,f32(width-12),16),detail,.TEXT)
        y+=detail.h
    }
    legend:=ui.Rect{x,y,width,21}
    legend_height:=memory_legend(ctx,legend,false)
    if y+legend_height+28+MEMORY_LANE_HEIGHT<=cnt.body.y+cnt.body.h || cnt.body.h>=175 {
        legend.h=legend_height
        ui.draw_rect(ctx,legend,ctx.style.colors[.PANEL_BG])
        ui.draw_box(ctx,legend,MEMORY_GRID_BORDER)
        _=memory_legend(ctx,legend,true)
        y+=legend_height
    }
    if t.message!="" && cnt.body.h>=163 {
        note:=ui.Rect{x,y,width,22}
        ui.draw_control_text(ctx,fit_text(t.message,f32(width-12),16),note,.SECONDARY_TEXT)
        y+=note.h
    }

    header:=ui.Rect{x,y+3,width,28}
    area:=ui.Rect{x+label_width,header.y,max(0,width-label_width),max(0,cnt.body.y+cnt.body.h-header.y)}
    span:=max(int(area.w),steps*MEMORY_STEP_MIN_WIDTH)
    offset:=int(cnt.scroll.x)
    grid:=Memory_Timeline{clip=area,origin=area.x-cnt.scroll.x,width=span,steps=steps,
        first=min(steps,offset*steps/span),past_last=min(steps,((offset+int(area.w))*steps+span-1)/span)}
    ui.draw_rect(ctx,header,ctx.style.colors[.TITLE_BG])
    ui.draw_box(ctx,header,ctx.style.colors[.BORDER])
    ui.draw_control_text(ctx,"Storage",{header.x+1,header.y,label_width-1,header.h},.TITLE_TEXT)
    ui.push_clip_rect(ctx,grid.clip)
    for at in grid.first..<grid.past_last {
        cell:=memory_step_cell(grid,header,at)
        ui_id(ctx,at)
        if ui.button_pressed(ctx,ui.get_id(ctx,"step"),cell) { memory_jump(a,at,0) }
        ui.pop_id(ctx)
        memory_grid_cell(ctx,cell,at==v.cursor,false,true)
        title:=fmt.tprintf("%d %s",at+1,t.steps[at].label)
        ui.draw_control_text(ctx,fit_text(title,f32(cell.w-10),16),cell,.TITLE_TEXT)
    }
    ui.pop_clip_rect(ctx)

    lanes_y:=header.y+header.h
    lanes:=ui.Rect{x,lanes_y,width,max(0,cnt.body.y+cnt.body.h-lanes_y)}
    grid.clip.y,grid.clip.h=lanes.y,lanes.h
    layout.next_row=lanes_y-cnt.body.y-ctx.style.padding
    layout.extent.y=layout.next_row
    ui.push_clip_rect(ctx,lanes)
    defer ui.pop_clip_rect(ctx)
    ui.draw_rect(ctx,lanes,ctx.style.colors[.BASE])
    ui.draw_box(ctx,lanes,ctx.style.colors[.BORDER])
    ui.draw_rect(ctx,{x+label_width,lanes.y,1,lanes.h},ctx.style.colors[.BORDER])
    saved_spacing:=ctx.style.spacing
    ctx.style.spacing=0
    defer { ctx.style.spacing=saved_spacing }
    if len(t.tracks)<=1 { row(ctx); ui.caption(ctx,"No tracked storage on this path."); return }
    // The pinned lane, then the selected path's own storage, come first so a
    // long procedure or a collapsed arena group cannot hide them.
    if v.pin>0 && v.pin<len(t.tracks) { memory_lane(a,v.pin,label_width,grid) }
    for &track,id in t.tracks { if id>0 && id!=v.pin && memory_lane_on_path(&track) { memory_lane(a,id,label_width,grid) } }
    groups:=make(map[int]bool,context.temp_allocator)
    for &track,id in t.tracks {
        if id==0 || id==v.pin || memory_lane_on_path(&track) { continue }
        if track.arena=="" || track.instance==nil {
            memory_lane(a,id,label_width,grid)
            continue
        }
        group:=track.instance.allocator
        if groups[group] { continue }
        groups[group]=true
        ui_id(ctx,group)
        row(ctx,30); group_row:=ui.layout_next(ctx)
        label:=ui.Rect{group_row.x,group_row.y,label_width,group_row.h}
        ui.draw_rect(ctx,group_row,ctx.style.colors[.TITLE_BG])
        ui.draw_box(ctx,group_row,ctx.style.colors[.BORDER])
        arrow:=ui.Icon.EXPANDED if v.expanded[group] else ui.Icon.COLLAPSED
        ui.draw_icon(ctx,arrow,{label.x+4,label.y+6,18,18},ctx.style.colors[.ACCENT])
        name:=fit_text(track.arena,f32(label.w-30),16)
        ui.draw_control_text(ctx,name,{label.x+19,label.y,max(0,label.w-19),label.h},.TITLE_TEXT)
        if ui.button_pressed(ctx,ui.get_id(ctx,"allocator lanes"),label) { v.expanded[group]=!v.expanded[group] }
        ui.push_clip_rect(ctx,grid.clip)
        for at in grid.first..<grid.past_last {
            step:=&t.steps[at]
            cell:=memory_step_cell(grid,group_row,at)
            memory_grid_cell(ctx,cell,at==v.cursor,false,false)
            if step.reset_arena=="" { continue }
            member:=0
            for used in step.uses {
                item:=&t.tracks[used]
                if item.instance!=nil && item.instance.allocator==group && item.last==at { member=used; break }
            }
            if member==0 { continue }
            ui_id(ctx,at)
            if ui.button_pressed(ctx,ui.get_id(ctx,"reset"),cell) { memory_jump(a,at,member) }
            ui.pop_id(ctx)
            memory_mark(ctx,.End,cell.x+11,cell.y+cell.h/2)
            ui.draw_control_text(ctx,"Arena reset",{cell.x+17,cell.y,cell.w-17,cell.h},.TITLE_TEXT)
        }
        ui.pop_clip_rect(ctx)
        ui.pop_id(ctx)
        if v.expanded[group] {
            for member,index in t.tracks {
                if index!=v.pin && member.instance!=nil && member.instance.allocator==group && !member.instance.focused {
                    memory_lane(a,index,label_width,grid,12)
                }
            }
        }
    }
}
