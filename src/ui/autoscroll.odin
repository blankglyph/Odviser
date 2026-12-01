package ui

Scroll_Region :: struct {
    root,panel:^Container,
    bounds,body:Rect,
}

Autoscroll :: struct {
    target,root:^Container,
    origin,limit:Vec2,
    fraction:[2]f64,
    last_time:f64,
    seen:Frame_Index,
}

// Use last frame's clipped regions to resolve the original press before the
// canvas processes middle-drag. Children are registered after their parents.
begin_autoscroll :: proc(c:^Context,modal:^Container,enabled:bool) {
    defer clear(&c.scroll_regions)
    pressed:=.MIDDLE in c.mouse_pressed_bits
    if pressed || .MIDDLE not_in c.mouse_down_bits { c.middle_captured=false }
    if !enabled || .ESCAPE in c.key_pressed_bits || .LEFT in c.mouse_pressed_bits ||
       .RIGHT in c.mouse_pressed_bits || c.wheel!={} {
        c.autoscroll={}
        return
    }
    if modal!=nil && c.autoscroll.root!=modal { c.autoscroll={} }
    if !pressed { return }
    if c.autoscroll.target!=nil {
        c.autoscroll={}; c.middle_captured=true; return
    }
    origin:=c.middle_press_point
    root:=modal; if root==nil { root=root_at(c,origin,c.frame-1) }
    for index:=len(c.scroll_regions)-1;index>=0;index-=1 {
        r:=c.scroll_regions[index]
        if r.root!=root || !contains(r.bounds,origin) { continue }
        if contains(r.body,origin) {
            c.autoscroll={target=r.panel,root=root,origin=origin,last_time=c.frame_time}
            c.middle_captured=true
            set_focus(c,0)
        }
        return
    }
}

register_scroll_region :: proc(c:^Context,w:^Container,r,body:Rect,extent:Vec2) {
    clipped:=intersection(clip(c),body)
    if clipped.w<=0 || clipped.h<=0 { return }
    append(&c.scroll_regions,Scroll_Region{c.root,w,intersection(clip(c),r),clipped})
    scroll:=&c.autoscroll
    if scroll.target!=w || scroll.root!=c.root || !contains(clipped,scroll.origin) { return }
    scroll.seen=c.frame
    scroll.limit={max(0,extent.x-body.w),max(0,extent.y-body.h)}
    elapsed:=clamp(c.frame_time-scroll.last_time,0,0.1)
    scroll.last_time=c.frame_time
    delta:=c.mouse_pos-scroll.origin
    for axis in 0..<2 {
        distance:=max(0,f64(abs(delta[axis]))-6)
        speed:=1.25*min(3600,distance*(3+0.04*distance))
        if delta[axis]<0 { speed= -speed }
        offset:=clamp(f64(w.scroll[axis])+scroll.fraction[axis]+speed*elapsed,0,f64(scroll.limit[axis]))
        w.scroll[axis]=i32(offset)
        scroll.fraction[axis]=offset-f64(w.scroll[axis])
    }
}

draw_autoscroll_origin :: proc(ctx:^Context,origin,limit:Vec2) {
    x,y:=origin.x,origin.y
    badge:=Rect{x-13,y-13,27,27}
    draw_rect(ctx,badge,ctx.style.colors[.BASE])
    draw_box(ctx,badge,ctx.style.colors[.ACCENT])
    draw_rect(ctx,{x-1,y-1,3,3},ctx.style.colors[.TEXT])
    tint:=ctx.style.colors[.TEXT]
    if limit.y>0 {
        draw_icon(ctx,.ARROW_UP,{x-8,y-16,16,16},tint)
        draw_icon(ctx,.ARROW_DOWN,{x-8,y,16,16},tint)
    }
    if limit.x>0 {
        draw_icon(ctx,.ARROW_LEFT,{x-16,y-8,16,16},tint)
        draw_icon(ctx,.ARROW_RIGHT,{x,y-8,16,16},tint)
    }
}
