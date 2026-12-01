package ui

import "core:testing"
import "core:unicode/utf8"

test_width :: proc(_:Font,s:string)->i32 { return i32(utf8.rune_count_in_string(s))*10 }
test_height :: proc(_:Font)->i32 { return 16 }

control_frame :: proc(c:^Context) {
    begin(c)
    _=begin_window(c,"Test",{0,0,240,100},{.NO_TITLE,.NO_SCROLL})
}
finish_controls :: proc(c:^Context) { end_window(c); end(c) }

@test
clipped_clicks_and_capture :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    control_frame(&c); finish_controls(&c)
    checked:=false
    for press,index in ([]Vec2{{15,15},{120,15},{15,15}}) {
        release:=Vec2{15,15} if index!=2 else Vec2{120,15}
        input_mouse_down(&c,press.x,press.y,.LEFT)
        input_mouse_up(&c,release.x,release.y,.LEFT)
        input_mouse_move(&c,release.x,release.y)
        control_frame(&c)
        push_clip_rect(&c,{5,5,90,25})
        layout_set_next(&c,{5,5,180,25},false)
        result:=checkbox(&c,"Enabled",&checked)
        testing.expect(t,(.CHANGE in result)==(index==0))
        pop_clip_rect(&c)
        finish_controls(&c)
    }
    testing.expect(t,checked)
}

@test
unicode_selection_replacement_and_navigation :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    bytes:[6]u8
    length:=copy(bytes[:],"Aé")
    id:=Id(42)
    control_frame(&c)
    set_focus(&c,id)
    input_text(&c,"猫😀")
    result:=textbox_raw(&c,bytes[:],&length,id,{5,5,180,25})
    testing.expect(t,.CHANGE in result && string(bytes[:length])=="猫")
    finish_controls(&c)
    control_frame(&c)
    input_key_down(&c,.BACKSPACE)
    _=textbox_raw(&c,bytes[:],&length,id,{5,5,180,25})
    testing.expect(t,length==0)
    testing.expect(t,caret_at(&c,"A猫Z",14)==1 && caret_at(&c,"A猫Z",17)==4)
    finish_controls(&c)
}

@test
clicked_field_keeps_focus_for_later_text_events :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    bytes:[32]u8; length:=0
    r:=Rect{5,5,180,25}
    id:=Id(12)
    control_frame(&c); _=textbox_raw(&c,bytes[:],&length,id,r); finish_controls(&c)
    input_mouse_move(&c,12,12); input_mouse_down(&c,12,12,.LEFT)
    control_frame(&c); _=textbox_raw(&c,bytes[:],&length,id,r); finish_controls(&c)
    input_mouse_up(&c,12,12,.LEFT)
    control_frame(&c); _=textbox_raw(&c,bytes[:],&length,id,r); finish_controls(&c)
    input_text(&c,"猫")
    control_frame(&c)
    result:=textbox_raw(&c,bytes[:],&length,id,r)
    testing.expect(t,c.focus_id==id && .CHANGE in result && string(bytes[:length])=="猫")
    finish_controls(&c)
}

@test
integer_stepper_clicks_arrows_and_stops_at_both_limits :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    control_frame(&c); finish_controls(&c)
    value:=1
    for step in ([]struct{x:i32,expected:int}{
        {15,1},{110,2},{65,2},{15,1},
        {110,2},{110,3},{110,4},{110,5},{110,6},{110,7},{110,8},{110,8},{15,7},
    }) {
        input_mouse_move(&c,step.x,15)
        input_mouse_down(&c,step.x,15,.LEFT); input_mouse_up(&c,step.x,15,.LEFT)
        control_frame(&c)
        layout_set_next(&c,{5,5,120,24},false)
        value=integer_stepper(&c,"Depth",value,1,8)
        testing.expect_value(t,value,step.expected)
        finish_controls(&c)
    }
}

@test
keyboard_activation_skips_disabled_controls :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    input_mouse_move(&c,10,10)
    control_frame(&c)
    _=action_button(&c,"Unavailable",false)
    _=action_button(&c,"Apply",true)
    finish_controls(&c)
    begin(&c,nil,true)
    _=begin_window(&c,"Test",{0,0,240,100},{.NO_TITLE,.NO_SCROLL})
    input_key_down(&c,.RETURN)
    testing.expect(t,!action_button(&c,"Unavailable",false))
    testing.expect(t,action_button(&c,"Apply",true))
    finish_controls(&c)
}

@test
radio_group_keeps_one_checked_and_skips_disabled_options :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    options:=[3]Radio_Option(int){{0,"A",false},{1,"B",true},{2,"C",false}}
    choice:=0
    cases:=[]struct { click:Vec2, tab:bool, keys:bit_set[Key], expected:int, activated:bool }{
        {},                                                // Initial layout
        {click={99,17},expected=2,activated=true},         // Third indicator
        {click={72,17},expected=2},                        // Disabled label
        {click={33,17},expected=0,activated=true},         // First label
        {click={33,17},expected=0,activated=true},         // Explicit reselection
        {tab=true,keys={.RIGHT},expected=2,activated=true},
        {keys={.RIGHT},expected=0,activated=true},
        {keys={.LEFT},expected=2,activated=true},
        {keys={.SPACE},expected=2,activated=true},
    }
    for step in cases {
        if step.click!=(Vec2{}) {
            input_mouse_move(&c,step.click.x,step.click.y)
            input_mouse_down(&c,step.click.x,step.click.y,.LEFT)
            input_mouse_up(&c,step.click.x,step.click.y,.LEFT)
        }
        for key in step.keys { input_key_down(&c,key); input_key_up(&c,key) }
        begin(&c,nil,step.tab)
        _=begin_window(&c,"Test",{0,0,240,100},{.NO_TITLE,.NO_SCROLL})
        next,activated:=radio_group(&c,"Mode",options,choice)
        testing.expect(t,next==step.expected && activated==step.activated)
        choice=next
        radio_count:=0
        for command in c.commands {
            icon,ok:=command.variant.(Command_Icon)
            if !ok || (icon.id!=.RADIO_ON && icon.id!=.RADIO_OFF) { continue }
            testing.expect(t,(icon.id==.RADIO_ON)==(radio_count==step.expected))
            if radio_count==1 { testing.expect(t,icon.color==c.style.colors[.DISABLED_TEXT]) }
            radio_count+=1
        }
        testing.expect(t,radio_count==3 && len(c.focus_order)==1)
        finish_controls(&c)
    }
}
