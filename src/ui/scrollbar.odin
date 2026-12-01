package ui

// Both axes use logical pixels and the full gutter as a hit target. Only the
// painted thumb changes thickness, so hovering never reflows panel content.
Scrollbar_State :: struct {
    id: Id,
    root: ^Container,
    grab: f64,
    hovered, dragging: bool,
}

// Called before laying out the next frame, when a gutter and a panel resize
// handle share an edge. Use the regions that were actually visible on screen.
scrollbar_at :: proc(c:^Context, point:Vec2) -> bool {
    root:=root_at(c,point,c.frame)
    for i:=len(c.scroll_regions)-1; i>=0; i-=1 {
        r:=c.scroll_regions[i]
        if r.root!=root || !contains(r.bounds,point) { continue }
        return !contains(r.body,point) && (point.x<r.body.x+r.body.w || point.y<r.body.y+r.body.h)
    }
    return false
}

scrollbar :: proc(c:^Context, track:Rect, axis:int, extent:i32, offset:^i32) {
    origin,length:=track.x,track.w
    if axis==1 { origin,length=track.y,track.h }
    limit:=max(0,extent-length)
    offset^=clamp(offset^,0,limit)
    if length<=0 || limit==0 { return }

    minimum:=min(c.style.thumb_size,max(1,length/2))
    size:=max(minimum,i32(i64(length)*i64(length)/i64(extent)))
    travel:=length-size
    if travel<=0 { return }
    position:=f64(offset^)*f64(travel)/f64(limit)
    start:=i32(position+0.5)
    state:=&c.scrollbar
    id:=get_id(c,"vertical scrollbar" if axis==1 else "horizontal scrollbar")
    if pressed_over(c,track) {
        c.active=id
        set_focus(c,id)
        state.id,state.root=id,c.root
        press:=c.press_point[axis]-origin
        if press>=start && press<start+size {
            // Keep the fractional position so pressing a very long file's
            // thumb doesn't snap the contents to the nearest track pixel.
            state.grab=f64(press)-position
        } else {
            state.grab=f64(size)/2
        }
    }
    held:=.LEFT in c.mouse_down_bits
    captured:=state.id==id && c.active==id
    if captured && (held || .LEFT in c.mouse_released_bits) {
        pointer:=c.mouse_pos[axis] if held else c.release_point[axis]
        position=clamp(f64(pointer-origin)-state.grab,0,f64(travel))
        offset^=i32(position/f64(travel)*f64(limit)+0.5)
        start=i32(position+0.5)
        if held { c.focus_seen=true }
        state.dragging=held
    }

    hovered:=(c.active==0 || c.active==id) && hot(c,track)
    state.hovered=state.hovered || hovered
    dragging:=captured && held
    thickness:=track.w if axis==1 else track.h
    inset:=thickness/3
    color:=c.style.colors[.SCROLL_THUMB]
    if hovered || dragging {
        inset=min(1,max(0,(thickness-1)/2))
        color=c.style.colors[.ACCENT] if dragging else c.style.colors[.SCROLL_HOVER]
    }
    thumb:=Rect{track.x+start,track.y+inset,size,track.h-2*inset}
    if axis==1 { thumb={track.x+inset,track.y+start,track.w-2*inset,size} }
    draw_rect(c,track,c.style.colors[.SCROLL_BASE])
    draw_rect(c,thumb,color)
}
