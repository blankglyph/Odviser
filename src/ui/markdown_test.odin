package ui

import "core:strings"
import "core:testing"
import "core:unicode/utf8"

@test
markdown_inline_preserves_identifiers_and_literal_code :: proc(t:^testing.T) {
    check :: proc(t:^testing.T,s:string,expected:[]Markdown_Span) {
        index:=0
        for span in markdown_spans(s) {
            if span.text=="" { continue }
            if !testing.expect(t,index<len(expected),s) { return }
            testing.expect_value(t,span,expected[index])
            index+=1
        }
        testing.expect_value(t,index,len(expected))
    }
    check(t,"set_user_id **x *and* y**",{{"set_user_id ",{}},{"x ",{.Strong}},{"and",{.Strong,.Italic}},{" y",{.Strong}}})
    check(t,"***both*** ~~old~~ _new_",{{"both",{.Strong,.Italic}},{" ",{}},{"old",{.Strike}},{" ",{}},{"new",{.Italic}}})
    check(t,"**[]int**",{{"[",{.Strong}},{"]int",{.Strong}}})
    check(t,"`**name**` and ``a`b``",{{"**name**",{.Code}},{" and ",{}},{"a`b",{.Code}}})
    check(t,"[API](guide(2).md)",{{"API",{.Link}},{"(guide(2).md)",{.Address}}})
    check(t,"![Diagram](local.png)",{{"Diagram",{.Link}},{"(local.png)",{.Address}}})
    check(t,"\\*literal\\*",{{"*literal",{}},{"*",{}}})
    check(t,"**unfinished",{{"**",{}},{"unfinished",{}}})
    check(t,"unclosed `code",{{"unclosed `code",{}}})
}

@test
markdown_blocks_use_native_fonts_and_keep_examples_literal :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    c.style.emphasis_font=2
    fonts:=Markdown_Fonts{title=3,subtitle=4,code=5,italic=6,bold_italic=7}
    source:="# Usage\r\n## Inputs\n- **name**: `string`\n1. *Read*\n> A quote\n\n---\n~~~odin\n# not a heading\n**literal**\n~~~\nFinal line"
    begin(&c)
    _=begin_window(&c,"Test",{0,0,440,550},{.NO_TITLE,.NO_SCROLL})
    markdown(&c,source,fonts)
    finish_controls(&c)
    drawn:=make(map[string]Font,context.temp_allocator)
    for cmd in c.commands { if text,ok:=cmd.variant.(Command_Text); ok { drawn[text.str]=text.font } }
    for item in ([]struct {s:string,font:Font}{
        {"Usage",3},{"Inputs",4},{"•",2},{"name",2},{"string",5},{"1.",2},{"Read",6},
        {"A quote",0},{"# not a heading",5},{"**literal**",5},{"Final line",0},
    }) {
        actual,ok:=drawn[item.s]
        testing.expect(t,ok && actual==item.font,item.s)
    }
    testing.expect(t,"# Usage" not_in drawn && "~~~odin" not_in drawn && "---" not_in drawn)
}

@test
markdown_tables_wrapping_and_scroll :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    cells:=markdown_cells("| a \\| b | `one | two` |")
    if testing.expect_value(t,len(cells),2) {
        testing.expect_value(t,cells[0],"a \\| b")
        testing.expect_value(t,cells[1],"`one | two`")
    }
    lines:=text_lines(&c,"hello world",60,Font(1),20)
    if testing.expect_value(t,len(lines),3) {
        testing.expect_value(t,lines[0],Text_Line{0,0})
        testing.expect_value(t,lines[1],Text_Line{0,6})
    }
    value:=strings.concatenate({"Name | Type\n--- | ---\ncount | `int`\n**Word** ",strings.repeat("猫",100,context.temp_allocator),"\n```odin\n**raw**"},context.temp_allocator)
    frame :: proc(c:^Context,value:string) {
        begin(c)
        _=begin_window(c,"Test",{0,0,240,100},{.NO_TITLE})
        markdown(c,value,{code=5})
        finish_controls(c)
    }
    frame(&c,value)
    cnt:=get_container(&c,"Test")
    testing.expect(t,cnt.content_size.y>cnt.body.h)
    found:=false
    for cmd in c.commands { if text,ok:=cmd.variant.(Command_Text); ok {
        if text.str=="int" && text.font==5 { found=true }
        testing.expect(t,!strings.contains(text.str,"|") && utf8.valid_string(text.str))
    } }
    testing.expect(t,found)
    frame(&c,value)
    cnt.scroll.y=cnt.content_size.y-cnt.body.h+2*c.style.padding
    frame(&c,value)
    found=false
    for cmd in c.commands { if text,ok:=cmd.variant.(Command_Text); ok && text.str=="**raw**" && text.font==5 { found=true } }
    testing.expect(t,found,"An unclosed code fence stays literal through the end of a scrolled document")
}
