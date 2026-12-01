package ui

import "core:testing"

@test
autoscroll_targets_visible_content_and_respects_modal_capture :: proc(t:^testing.T) {
    c:Context
    init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    window:=get_container(&c,"Window")
    dialog:=get_container(&c,"Dialog")
    push_id(&c,"Window"); list:=get_container(&c,"List"); pop_id(&c)

    frame :: proc(c:^Context,now:f64,modal:^Container=nil,show_list:=true) {
        begin(c,modal,now=now)
        window:=get_container(c,"Window"); window.content_size={0,500}
        _=begin_window(c,"Window",{0,0,200,150},{.NO_TITLE})
        if show_list {
            list:=get_container(c,"List"); list.content_size={0,400}
            layout_set_next(c,{20,20,140,100},false)
            begin_panel(c,"List"); end_panel(c)
        }
        end_window(c)
        if modal!=nil {
            modal.content_size={0,300}
            _=begin_window(c,"Dialog",{120,90,130,130},{.NO_TITLE})
            end_window(c)
        }
        end(c)
    }
    frame(&c,0)
    input_mouse_down(&c,45,45,.MIDDLE)
    input_mouse_move(&c,45,45)
    frame(&c,1)
    testing.expect(t,c.autoscroll.target==list && c.middle_captured)
    input_mouse_up(&c,45,45,.MIDDLE)
    // 100 px from the marker gives 94 px outside the neutral zone.
    // At 1.25 times the original curve, 0.1 seconds advances 79 pixels.
    input_mouse_move(&c,250,145)
    frame(&c,1.1)
    testing.expect(t,list.scroll=={0,79} && window.scroll=={} && !c.middle_captured)
    frame(&c,1.2,dialog)
    testing.expect(t,c.autoscroll.target==nil && list.scroll.y==79)
    input_mouse_down(&c,45,45,.MIDDLE)
    frame(&c,1.3,dialog)
    testing.expect(t,c.autoscroll.target==nil)
    input_mouse_up(&c,45,45,.MIDDLE)
    input_mouse_down(&c,135,105,.MIDDLE)
    frame(&c,1.4,dialog)
    testing.expect(t,c.autoscroll.target==dialog)
    input_scroll(&c,0,28)
    frame(&c,1.5,dialog)
    testing.expect(t,c.autoscroll.target==nil)
    input_mouse_up(&c,135,105,.MIDDLE)
    frame(&c,1.6)
    // Clicking the child's scrollbar must not start its scrollable parent.
    input_mouse_down(&c,155,45,.MIDDLE)
    frame(&c,1.7)
    testing.expect(t,c.autoscroll.target==nil)
    input_mouse_up(&c,155,45,.MIDDLE)
    input_mouse_down(&c,45,45,.MIDDLE)
    frame(&c,1.8)
    testing.expect(t,c.autoscroll.target==list)
    frame(&c,1.9,show_list=false)
    testing.expect(t,c.autoscroll.target==nil)
}
