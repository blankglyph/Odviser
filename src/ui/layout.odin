package ui

import "base:runtime"

get_layout :: proc(c: ^Context) -> ^Layout { return &c.layouts[len(c.layouts)-1] }

layout_row :: proc(c: ^Context, widths: []i32, height: i32) {
    l:=get_layout(c)
    assert(len(widths)>0 && len(widths)<=len(l.widths))
    l.columns=copy(l.widths[:],widths)
    l.column,l.x,l.intrinsic_x,l.row_y,l.height=0,0,0,l.next_row,height
}

layout_set_next :: proc(c: ^Context, r: Rect, relative: bool) {
    l:=get_layout(c)
    l.override,l.has_override,l.relative=r,true,relative
}

layout_next :: proc(c: ^Context) -> Rect {
    l:=get_layout(c)
    r:Rect
    right,bottom:i32
    if l.has_override {
        l.has_override=false
        r=l.override
        if !l.relative { return r }
        right,bottom=r.x+r.w,r.y+r.h
    } else {
        if l.column==l.columns { l.x,l.intrinsic_x,l.row_y,l.column=0,0,l.next_row,0 }
        width,height:=l.widths[l.column],l.height
        r={l.x,l.row_y,width,height}
        l.column+=1
        if width<0 { r.w=max(0,l.body.w-r.x+width+1) }
        else if width==0 { r.w=c.style.size.x }
        if height<0 { r.h=max(0,l.body.h-r.y+height+1) }
        else if height==0 { r.h=c.style.size.y }

        // A cell can fill the viewport without contributing that space to
        // scrollable content. Keep fixed columns measured on either side.
        right=l.intrinsic_x+(0 if width<0 else r.w)
        bottom=r.y+(0 if height<0 else r.h)
    }
    l.x=r.x+r.w+c.style.spacing
    l.intrinsic_x=right+c.style.spacing
    l.next_row=max(l.next_row,r.y+r.h+c.style.spacing)
    l.extent={max(l.extent.x,right),max(l.extent.y,bottom)}
    r.x+=l.body.x
    r.y+=l.body.y
    return r
}

get_container :: proc(c: ^Context, name: string) -> ^Container {
    id:=get_id(c,name)
    if w,ok:=c.containers[id]; ok { return w }
    w:=new(Container,runtime.default_context().allocator)
    w.open=true
    c.containers[id]=w
    return w
}
open_popup :: proc(c:^Context,name:string) {
    w:=get_container(c,name); w.open=true
    c.hover_root=w
}

hot :: proc(c:^Context,r:Rect) -> bool {
    return c.root==c.hover_root && contains(r,c.mouse_pos) && contains(clip(c),c.mouse_pos)
}
pressed_over :: proc(c:^Context,r:Rect)->bool {
    return .LEFT in c.mouse_pressed_bits && c.root==c.press_root && contains(r,c.press_point) && contains(clip(c),c.press_point)
}
released_over :: proc(c:^Context,r:Rect)->bool {
    return .LEFT in c.mouse_released_bits && c.root==c.release_root && contains(r,c.release_point) && contains(clip(c),c.release_point)
}

scrollable_body :: proc(r:Rect,extent:Vec2,scrollbar_size:i32) -> Rect {
    body:=r
    vertical:=extent.y>r.h
    horizontal:=extent.x>r.w-(scrollbar_size if vertical else 0)
    if extent.y>r.h-(scrollbar_size if horizontal else 0) { body.w=max(0,r.w-scrollbar_size) }
    if horizontal { body.h=max(0,r.h-scrollbar_size) }
    return body
}

start_body :: proc(c:^Context,w:^Container,r:Rect,opt:Options) {
    body:=r
    p,s:=c.style.padding,c.style.scrollbar_size
    extent:=w.content_size+Vec2{2*p,2*p}
    if .NO_SCROLL not_in opt {
        body=scrollable_body(r,extent,s)
        vertical,horizontal:=body.w<r.w,body.h<r.h
        if vertical || horizontal { register_scroll_region(c,w,r,body,extent) }
        if vertical { scrollbar(c,{body.x+body.w,body.y,s,body.h},1,extent.y,&w.scroll.y) } else { w.scroll.y=0 }
        if horizontal { scrollbar(c,{body.x,body.y+body.h,body.w,s},0,extent.x,&w.scroll.x) } else { w.scroll.x=0 }
        if (vertical || horizontal) && hot(c,r) { c.scroll_target=w }
    } else { w.scroll={} }
    w.body=body
    push_clip_rect(c,body)
    l:=Layout{container=w,body={body.x+p-w.scroll.x,body.y+p-w.scroll.y,max(0,body.w-2*p),max(0,body.h-2*p)}}
    append(&c.layouts,l)
    layout_row(c,{-1},c.style.size.y)
}

begin_window :: proc(c:^Context,name:string,rect:Rect,opt:Options={},background:Role=.WINDOW_BG) -> bool {
    w:=get_container(c,name)
    if !w.open { return false }
    w.rect,w.root,w.last_frame=rect,true,c.frame
    c.layer+=1; w.layer=c.layer
    c.root=w
    push_id(c,name)
    push_clip_rect(c,rect)
    if .NO_FRAME not_in opt { draw_rect(c,rect,c.style.colors[background]) }
    body:=rect
    if .NO_TITLE not_in opt {
        height:=c.style.title_height
        title:=Rect{rect.x,rect.y,rect.w,height}
        draw_rect(c,title,c.style.colors[.TITLE_BG])
        old_font:=c.style.font; c.style.font=c.style.heading_font
        draw_control_text(c,name,{title.x+5,title.y,max(0,title.w-height-5),height},.TITLE_TEXT)
        c.style.font=old_font
        if .NO_CLOSE not_in opt {
            cross:=Rect{rect.x+rect.w-height,rect.y,height,height}
            if hot(c,cross) { draw_surface(c,{cross.x+3,cross.y+3,cross.w-6,cross.h-6},c.style.colors[.BUTTON_HOVER]) }
            draw_icon(c,.CLOSE,cross,c.style.colors[.TITLE_TEXT])
            id:=get_id(c,"title close")
            if pressed_over(c,cross) { c.active=id }
            if released_over(c,cross) && c.active==id { w.open=false }
        }
        body.y+=height; body.h=max(0,body.h-height)
    }
    start_body(c,w,body,opt)
    return true
}
end_panel :: proc(c:^Context) {
    l:=pop(&c.layouts)
    if c.autoscroll.target==l.container && c.autoscroll.seen==c.frame { draw_autoscroll_origin(c,c.autoscroll.origin,c.autoscroll.limit) }
    l.container.content_size=l.extent
    pop_clip_rect(c)
    pop_id(c)
}
end_window :: proc(c:^Context) {
    end_panel(c)
    pop_clip_rect(c)
    c.root=nil
}
begin_panel :: proc(c:^Context,name:string) {
    w:=get_container(c,name)
    w.rect=layout_next(c)
    push_id(c,name)
    draw_rect(c,w.rect,c.style.colors[.PANEL_BG])
    start_body(c,w,w.rect,{})
}
