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
    check(t,"[API](guide(2).md)",{{"API",{.Link}}})
    check(t,"![Diagram](local.png)",{{"Diagram",{.Link,.Image}}})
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

@test
markdown_fences_retain_language_and_literal_content :: proc(t:^testing.T) {
    source:="  ````  Py\tlinenums\r\n\t**λ**  \r\n```\r\n~~~~\r\n ````` \r\n~~~\n~~~\n```custom-tag more\n\n# heading"
    doc:=markdown_parse(source)
    if !testing.expect_value(t,len(doc.fences),3) { return }
    for expected,i in ([]struct { start,end:int, language:string }{{1,4,"Py"},{6,6,""},{8,10,"custom-tag"}}) {
        fence:=doc.fences[i]
        testing.expect_value(t,fence.language,expected.language)
        testing.expect_value(t,fence.start,expected.start)
        testing.expect_value(t,fence.end,expected.end)
        testing.expect_value(t,len(fence.colors),0)
    }
    testing.expect_value(t,doc.lines[1],"    **λ**  ")
    testing.expect_value(t,doc.lines[2],"```")
    testing.expect_value(t,doc.lines[3],"~~~~")
    testing.expect_value(t,doc.lines[9],"# heading")
}

@test
markdown_code_wraps_before_coloring_and_scrolls_through_a_span :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    doc:=markdown_parse("~~~test\r\n\tfoo  \"λ猫0123456789abcdef0123456789abcdef0123456789abcdef\"  \r\n\r\nend\r\n~~~")
    line:=doc.lines[1]
    first,second:=Color{1,2,3,255},Color{4,5,6,255}
    colors:=[][]Markdown_Code_Span{{{4,first},{7,second},{9,first},{len(line),second}},nil,{{3,first}}}
    frame :: proc(c:^Context,doc:Markdown_Document,w,h:i32) {
        begin(c)
        _=begin_window(c,"Test",{0,0,w,h},{.NO_TITLE})
        markdown(c,doc,{code=5})
        finish_controls(c)
    }
    for width in ([]i32{145,265}) {
        doc.fences[0].colors=nil
        frame(&c,doc,width,380)
        plain:=make([dynamic]Command_Text,allocator=context.temp_allocator)
        for cmd in c.commands { if text,ok:=cmd.variant.(Command_Text); ok && text.font==5 {
            text.str=strings.clone(text.str,context.temp_allocator)
            append(&plain,text)
        } }
        height:=get_container(&c,"Test").content_size.y
        doc.fences[0].colors=colors
        frame(&c,doc,width,380)
        testing.expect_value(t,get_container(&c,"Test").content_size.y,height)
        row,offset,total:=0,0,0
        for cmd in c.commands { if text,ok:=cmd.variant.(Command_Text); ok && text.font==5 {
            if !testing.expect(t,row<len(plain)) { return }
            original:=plain[row]
            testing.expect(t,utf8.valid_string(text.str) && strings.has_prefix(original.str[offset:],text.str))
            testing.expect_value(t,text.pos,original.pos+Vec2{test_width(5,original.str[:offset]),0})
            testing.expect_value(t,text.color,second if total>=4 && total<7 || total>=9 && total<len(line) else first)
            offset+=len(text.str); total+=len(text.str)
            if offset==len(original.str) { row+=1; offset=0 }
        } }
        testing.expect_value(t,row,len(plain))
        testing.expect_value(t,total,len(line)+3)
    }
    frame(&c,doc,145,90)
    frame(&c,doc,145,90)
    cnt:=get_container(&c,"Test")
    cnt.scroll.y=cnt.content_size.y-cnt.body.h+2*c.style.padding
    frame(&c,doc,145,90)
    tail,last:=false,false
    for cmd in c.commands { if text,ok:=cmd.variant.(Command_Text); ok && text.font==5 {
        if text.str=="end" && text.color==first { last=true }
        if text.color==second { tail=true }
    } }
    testing.expect(t,tail && last && cnt.scroll.y>0)
}

@test
markdown_reuses_geometry_across_frames_and_clips_scrolled_links :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    value:=strings.concatenate({"# Top\n",strings.repeat("wrapped paragraph with \t**bold** and inline `code`\n",200,context.temp_allocator),
        "![Image](picture.png) [Bottom](guide.md)"},context.temp_allocator)
    doc:=markdown_parse(value)
    cache:Markdown_Layout
    defer markdown_layout_destroy(&cache)
    frame :: proc(c:^Context,cache:^Markdown_Layout,doc:Markdown_Document,width:i32) {
        begin(c)
        _=begin_window(c,"Read",{0,0,width,120},{.NO_TITLE})
        markdown_layout(c,cache,doc,{code=5},width-36,1,context.allocator)
        _,_=markdown_draw(c,cache,true)
        finish_controls(c)
    }
    frame(&c,&cache,doc,440)
    height:=cache.extent.y
    testing.expect(t,height>4000 && len(c.commands)<50 && len(cache.pieces)>200)
    cnt:=get_container(&c,"Read")
    cnt.scroll.y=height
    // A cache hit must do no measuring at all, even after a long scroll.
    c.text_width=nil
    frame(&c,&cache,doc,440)
    found:=false
    for item in c.commands { if text,ok:=item.variant.(Command_Text); ok && text.str=="Bottom" { found=true } }
    testing.expect(t,found && len(c.commands)<50)
    for item in cache.pieces {
        if item.text=="Bottom" { testing.expect_value(t,item.link,"guide.md") }
        if item.text=="Image" { testing.expect(t,item.image && item.link=="picture.png") }
    }
    c.text_width=test_width
    frame(&c,&cache,doc,180)
    testing.expect(t,cache.extent.y>height)
}

@test
markdown_native_fit_respects_graphemes_and_partial_first_rows :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    // Deliberately return a byte count inside the second grapheme.
    fit :: proc(_:Font,s:string,width:i32) -> int { return min(len(s),int(width)) }
    value:="A猫B"
    rows:=text_lines(&c,value,3,first_width=0,fit=fit)
    if testing.expect_value(t,len(rows),4) {
        testing.expect_value(t,rows[0],Text_Line{0,0})
        testing.expect_value(t,rows[1],Text_Line{0,1})
        testing.expect_value(t,rows[2],Text_Line{1,4})
        testing.expect_value(t,rows[3],Text_Line{4,5})
    }
    long:=strings.repeat("a",400,context.temp_allocator)
    rows=text_lines(&c,long,350,fit=fit)
    if testing.expect_value(t,len(rows),2) { testing.expect_value(t,rows[0].end,350) }
}

@test
markdown_targets_only_draw_on_hover_and_images_never_navigate :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    cache:Markdown_Layout
    defer markdown_layout_destroy(&cache)
    doc:=markdown_parse("Use [`invoke`](../../../arch/x86_64/syscall.asm) now. ![CPU](graph.png)")
    markdown_layout(&c,&cache,doc,{code=5},440,1,context.allocator)
    frame :: proc(c:^Context,cache:^Markdown_Layout) -> (hover,click:string) {
        begin(c)
        _=begin_window(c,"Read",{0,0,480,120},{.NO_TITLE,.NO_SCROLL})
        hover,click=markdown_draw(c,cache,true)
        finish_controls(c)
        return
    }
    lookup :: proc(c:^Context,s:string) -> (pos:Vec2) {
        for item in c.commands {
            if text,ok:=item.variant.(Command_Text); ok && text.str==s { return text.pos }
        }
        return
    }
    path:="../../../arch/x86_64/syscall.asm"
    _,_=frame(&c,&cache)
    link,img:=lookup(&c,"invoke"),lookup(&c,"CPU")
    testing.expect(t,link.x>0 && img.x>link.x && link.y==img.y)
    testing.expect(t,lookup(&c,path).x==0 && lookup(&c,"graph.png").x==0)
    for pos,i in ([2]Vec2{link,img}) {
        p:=pos+Vec2{2,2}
        input_mouse_move(&c,p.x,p.y)
        input_mouse_down(&c,p.x,p.y,.LEFT); input_mouse_up(&c,p.x,p.y,.LEFT)
        hovered,clicked:=frame(&c,&cache)
        target:=path if i==0 else "graph.png"
        testing.expect(t,lookup(&c,target).y>pos.y)
        testing.expect_value(t,hovered,path if i==0 else "")
        testing.expect_value(t,clicked,hovered)
    }
    input_mouse_move(&c,460,90)
    hover,click:=frame(&c,&cache)
    testing.expect(t,hover=="" && click=="" && lookup(&c,"graph.png").x==0)
}
