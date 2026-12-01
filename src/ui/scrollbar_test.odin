package ui

import "core:testing"

scrollbar_test_frame :: proc(c:^Context,axis:int,extent:i32,modal:^Container=nil) {
    begin(c,modal)
    w:=get_container(c,"Panel")
    w.content_size={}
    w.content_size[axis]=extent-2*c.style.padding
    bounds:=Rect{0,0,160,80} if axis==0 else Rect{0,0,80,160}
    _=begin_window(c,"Panel",bounds,{.NO_TITLE})
    end_window(c)
    end(c)
}

scrollbar_test_thumb :: proc(t:^testing.T,c:^Context,role:Role) -> Rect {
    for command in c.commands {
        if r,ok:=command.variant.(Command_Rect); ok && r.color==c.style.colors[role] { return r.rect }
    }
    testing.expect(t,false,"Expected scrollbar thumb color")
    return {}
}

@test
scrollbar_feedback_and_captured_drag_on_both_axes :: proc(t:^testing.T) {
    for axis in 0..<2 {
        c:Context
        init(&c,nil,nil); defer destroy(&c)
        w:=get_container(&c,"Panel")
        extent:i32=20000
        w.scroll[axis]=413
        scrollbar_test_frame(&c,axis,extent)
        idle:=scrollbar_test_thumb(t,&c,.SCROLL_THUMB)
        testing.expect(t,!c.scrollbar.hovered)
        point:=Vec2{24,79} if axis==0 else Vec2{79,24}
        testing.expect(t,scrollbar_at(&c,point))
        input_mouse_move(&c,point.x,point.y)
        scrollbar_test_frame(&c,axis,extent)
        hover:=scrollbar_test_thumb(t,&c,.SCROLL_HOVER)
        testing.expect(t,c.scrollbar.hovered && w.scroll[axis]==413)
        testing.expect(t,(hover.w>idle.w || hover.h>idle.h) && contains(hover,Vec2{24,75} if axis==0 else Vec2{75,24}))

        input_mouse_down(&c,point.x,point.y,.LEFT)
        scrollbar_test_frame(&c,axis,extent)
        _=scrollbar_test_thumb(t,&c,.ACCENT)
        testing.expect(t,c.scrollbar.dragging && w.scroll[axis]==413,"Grabbing a partially scrolled thumb preserves the exact content offset")
        point[axis]+=16
        point[1-axis]= -50
        input_mouse_move(&c,point.x,point.y)
        scrollbar_test_frame(&c,axis,extent)
        // A 32-pixel thumb travels 128 pixels over 19,840 pixels of content.
        testing.expect(t,w.scroll[axis]==413+2480 && !c.scrollbar.hovered && c.scrollbar.dragging)
        point[axis]=300
        input_mouse_up(&c,point.x,point.y,.LEFT)
        scrollbar_test_frame(&c,axis,extent)
        testing.expect(t,w.scroll[axis]==extent-160 && !c.scrollbar.dragging && c.scrollbar.id==0)
        _=scrollbar_test_thumb(t,&c,.SCROLL_THUMB)

        point[axis],point[1-axis]=80,74
        input_mouse_down(&c,point.x,point.y,.LEFT)
        input_mouse_up(&c,point.x,point.y,.LEFT)
        scrollbar_test_frame(&c,axis,extent)
        testing.expect(t,w.scroll[axis]==(extent-160)/2,"A quick track click centers the thumb immediately")
    }
}

@test
scrollbar_capture_ends_when_hidden_or_blocked_by_a_dialog :: proc(t:^testing.T) {
    c:Context
    init(&c,nil,nil); defer destroy(&c)
    w:=get_container(&c,"Panel")
    dialog:=get_container(&c,"Dialog")
    scrollbar_test_frame(&c,1,1000)
    input_mouse_move(&c,74,10)
    input_mouse_down(&c,74,10,.LEFT)
    scrollbar_test_frame(&c,1,1000)
    testing.expect(t,c.scrollbar.dragging)
    input_mouse_move(&c,74,120)
    scrollbar_test_frame(&c,1,1000,dialog)
    testing.expect(t,!c.scrollbar.hovered && c.scrollbar.id==0 && w.scroll.y==0)
    input_mouse_up(&c,74,120,.LEFT)
    scrollbar_test_frame(&c,1,1000)
    input_mouse_down(&c,74,120,.LEFT)
    scrollbar_test_frame(&c,1,1000)
    testing.expect(t,c.scrollbar.dragging && w.scroll.y>0)
    scrollbar_test_frame(&c,1,100)
    testing.expect(t,c.scrollbar.id==0 && !c.scrollbar.hovered && w.scroll.y==0)
    testing.expect(t,!scrollbar_at(&c,{74,120}))
}
