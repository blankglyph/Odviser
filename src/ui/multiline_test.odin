package ui

import "core:testing"
import "core:strings"

@test
multiline_text_preserves_paragraphs_and_graphemes :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    value:="one two\n\ne\u0301猫\n"
    lines:=text_lines(&c,value,45)
    expected:=[]string{"one ","two","","e\u0301猫",""}
    if testing.expect_value(t,len(lines),len(expected)) {
        for line,i in lines { testing.expect_value(t,value[line.start:line.end],expected[i]) }
    }
    lines=text_lines(&c,value,1)
    testing.expect_value(t,len(lines),11)
    testing.expect_value(t,value[lines[8].start:lines[8].end],"e\u0301")

    wrapped:="one two"
    lines=text_lines(&c,wrapped,45)
    c.editor.selection={7,7}
    c.key_pressed_bits={.UP}
    text_line_navigation(&c,wrapped,lines)
    c.key_pressed_bits={.END}
    text_line_navigation(&c,wrapped,lines)
    testing.expect_value(t,c.editor.selection,[2]int{4,4})
    c.key_pressed_bits={.HOME}
    text_line_navigation(&c,wrapped,lines)
    testing.expect_value(t,c.editor.selection,[2]int{0,0})
}

@test
multiline_typing_navigation_paste_and_undo :: proc(t:^testing.T) {
    paste :: proc(_:rawptr)->(string,bool) { return "First\r\n\r\n猫",true }
    c:Context; init(&c,nil,paste); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    frame :: proc(c:^Context,value:string) -> string {
        begin(c)
        _=begin_window(c,"Test",{0,0,220,90},{.NO_TITLE,.NO_SCROLL})
        layout_row(c,{-1},-1)
        text,_:=multiline_textbox(c,"Body",42,value)
        finish_controls(c)
        return text
    }
    set_focus(&c,42)
    value:=frame(&c,"")
    input_text(&c,"First"); value=frame(&c,value)
    input_key_down(&c,.RETURN); input_key_up(&c,.RETURN); value=frame(&c,value)
    input_text(&c,"Second"); value=frame(&c,value)
    testing.expect_value(t,value,"First\nSecond")
    testing.expect_value(t,c.focus_id,Id(42))
    input_key_down(&c,.UP); input_key_up(&c,.UP); value=frame(&c,value)
    testing.expect_value(t,c.editor.selection,[2]int{5,5})
    input_key_down(&c,.HOME); input_key_up(&c,.HOME); value=frame(&c,value)
    input_text(&c,"a"); value=frame(&c,value)
    testing.expect_value(t,value,"aFirst\nSecond")
    field_chord(&c,.A); value=frame(&c,value)
    field_chord(&c,.V); value=frame(&c,value)
    testing.expect_value(t,value,"First\n\n猫")
    field_chord(&c,.Z); value=frame(&c,value)
    testing.expect_value(t,value,"aFirst\nSecond")
    field_chord(&c,.A); value=frame(&c,value)
    long:=strings.repeat("Words and spaces. ",320,context.temp_allocator)
    input_text(&c,long); value=frame(&c,value)
    testing.expect_value(t,value,long)
    push_id(&c,"Test"); body:=get_container(&c,"Body"); pop_id(&c)
    testing.expect(t,body.scroll.y>0)
    field_chord(&c,.A); value=frame(&c,value)
    input_key_down(&c,.BACKSPACE); input_key_up(&c,.BACKSPACE); value=frame(&c,value)
    testing.expect_value(t,value,"")
    field_chord(&c,.Z); value=frame(&c,value)
    testing.expect_value(t,value,long)
}
