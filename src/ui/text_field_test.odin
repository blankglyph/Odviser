package ui

import "core:testing"

field_step :: proc(c:^Context,bytes:[]u8,length:^int,now:f64=1) -> Result {
    begin(c,now=now)
    _=begin_window(c,"Test",{0,0,240,100},{.NO_TITLE,.NO_SCROLL})
    result:=textbox_raw(c,bytes,length,Id(42),{5,5,210,25})
    finish_controls(c)
    return result
}

field_chord :: proc(c:^Context,key:Key,shift:=false) {
    input_key_down(c,.CTRL)
    if shift { input_key_down(c,.SHIFT) }
    input_key_down(c,key); input_key_up(c,key)
    if shift { input_key_up(c,.SHIFT) }
    input_key_up(c,.CTRL)
}

@test
text_field_word_keys_clipboard_and_history :: proc(t:^testing.T) {
    Clipboard :: struct { bytes:[80]u8, length:int }
    board:Clipboard
    set :: proc(ptr:rawptr,value:string)->bool {
        b:=cast(^Clipboard)ptr
        b.length=copy(b.bytes[:],value)
        return true
    }
    get :: proc(ptr:rawptr)->(string,bool) { b:=cast(^Clipboard)ptr; return string(b.bytes[:b.length]),true }
    c:Context; init(&c,set,get); defer destroy(&c)
    c.editor.clipboard_user_data=&board
    c.text_width,c.text_height=test_width,test_height
    bytes:[128]u8; length:=copy(bytes[:],"src/my-file.odin")
    set_focus(&c,42)
    _=field_step(&c,bytes[:],&length)
    input_key_down(&c,.END); input_key_up(&c,.END)
    _=field_step(&c,bytes[:],&length)
    field_chord(&c,.LEFT,true); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,c.editor.selection,[2]int{12,16})
    field_chord(&c,.C); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(board.bytes[:board.length]),"odin")
    field_chord(&c,.X); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"src/my-file.")
    field_chord(&c,.W); _=field_step(&c,bytes[:],&length)
    field_chord(&c,.W); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"src/")
    field_chord(&c,.Z); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"src/my-file")
    field_chord(&c,.Z,true); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"src/")
    board.length=copy(board.bytes[:],"hello\r\n猫")
    field_chord(&c,.V); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"src/hello 猫")
    field_chord(&c,.A); _=field_step(&c,bytes[:],&length)
    input_text(&c,"e\u0301"); _=field_step(&c,bytes[:],&length)
    input_key_down(&c,.BACKSPACE); input_key_up(&c,.BACKSPACE)
    _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,length,0)
    field_chord(&c,.Z); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"e\u0301")
    set_focus(&c,0); set_focus(&c,42)
    field_chord(&c,.Z); _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,string(bytes[:length]),"e\u0301")
}

field_has_caret :: proc(c:^Context)->bool {
    for item in c.commands {
        if r,ok:=item.variant.(Command_Rect); ok && r.color==c.style.colors[.ACCENT] && r.rect.w==2 && r.rect.h==16 { return true }
    }
    return false
}

@test
text_field_caret_blink_and_word_drag :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    bytes:[64]u8; length:=copy(bytes[:],"one two three")
    _=field_step(&c,bytes[:],&length)
    input_mouse_move(&c,12,15); input_mouse_down(&c,12,15,.LEFT); input_mouse_up(&c,12,15,.LEFT)
    _=field_step(&c,bytes[:],&length,2)
    testing.expect(t,field_has_caret(&c) && c.text_hovered)
    _=field_step(&c,bytes[:],&length,2.55)
    testing.expect(t,!field_has_caret(&c))
    _=field_step(&c,bytes[:],&length,3.05)
    testing.expect(t,field_has_caret(&c))
    input_mouse_move(&c,55,15); input_mouse_down(&c,55,15,.LEFT,2)
    _=field_step(&c,bytes[:],&length,3.55)
    testing.expect_value(t,c.editor.selection,[2]int{7,4})
    testing.expect(t,!field_has_caret(&c))
    input_mouse_move(&c,108,15); input_mouse_up(&c,108,15,.LEFT)
    _=field_step(&c,bytes[:],&length)
    testing.expect_value(t,c.editor.selection,[2]int{13,4})
    testing.expect_value(t,text_word_boundary("café  next",0,true),7)
    testing.expect_value(t,text_word_boundary("don't-stop",10,false),0)
}
