package ui

// A splitter occupies its own strip. Paint and hit-test the same rectangle so
// the grab handle never competes with an adjacent pane's scrollbar.
SPLITTER_WIDTH :: 9
Splitter :: struct {
    rect: Rect,
    vertical: bool,
}

draw_splitter :: proc(c:^Context,s:Splitter,hovered,dragging:bool) {
    r:=s.rect
    push_clip_rect(c,r); defer pop_clip_rect(c)
    draw_rect(c,r,c.style.colors[.SPLITTER_BG])
    line:=c.style.colors[.SPLITTER_LINE]
    grip:=c.style.colors[.SCROLL_HOVER]
    if hovered || dragging { line=c.style.colors[.ACCENT]; grip=c.style.colors[.TITLE_TEXT] }
    thickness:=i32(3) if dragging else i32(2) if hovered else i32(1)
    cx,cy:=r.x+r.w/2,r.y+r.h/2
    if s.vertical {
        draw_rect(c,{cx-thickness/2,r.y,thickness,r.h},line)
        draw_rect(c,{cx-1,cy-12,3,24},grip)
    } else {
        draw_rect(c,{r.x,cy-thickness/2,r.w,thickness},line)
        draw_rect(c,{cx-12,cy-1,24,3},grip)
    }
}
