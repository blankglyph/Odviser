package main

import "core:mem"
import "core:strings"
import "core:testing"

source_highlight_test_coverage :: proc(t:^testing.T,lines:[]string,highlights:[][]Source_Highlight_Span) {
    testing.expect(t,len(lines)==len(highlights))
    for line,index in lines {
        end:=0
        for span in highlights[index] {
            testing.expectf(t,span.start==end && span.end>span.start && span.end<=len(line),"Line %d has ordered, complete display spans",index)
            end=span.end
        }
        testing.expectf(t,end==len(line),"Line %d preserves every displayed byte, including whitespace",index)
    }
}

source_highlight_test_kind :: proc(t:^testing.T,lines:[]string,highlights:[][]Source_Highlight_Span,index:int,fragment:string,kind:Source_Highlight_Kind) {
    start:=strings.index(lines[index],fragment)
    testing.expectf(t,start>=0,"Line %d contains %q",index,fragment)
    if start<0 { return }
    covered:=0
    for span in highlights[index] {
        overlap:=min(span.end,start+len(fragment))-max(span.start,start)
        if overlap<=0 { continue }
        testing.expectf(t,span.kind==kind,"%q on line %d is %v, not %v",fragment,index,kind,span.kind)
        covered+=overlap
    }
    testing.expect(t,covered==len(fragment))
}

@test
source_highlighting_handles_multiline_lexemes_and_preserves_display_columns :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    allocator:=mem.dynamic_arena_allocator(&arena)
    source:="package fixture\r\n/* outer \"if\" 12\r\n\t/* inner */ return \"still comment\"\r\n*/ worker :: proc() {\r\n\tvalue := `first line\r\nsecond if /* comment */\r\nlast`\r\n\t_ = \"a\\\" // if 42\"\r\n\t_ = 'λ'\r\n}\r\n"
    lines,highlights:=source_highlight_lines(source,allocator)
    source_highlight_test_coverage(t,lines,highlights)
    testing.expect(t,len(lines)==11 && lines[2]=="    /* inner */ return \"still comment\"" && lines[10]=="")
    source_highlight_test_kind(t,lines,highlights,1,lines[1],.Comment)
    source_highlight_test_kind(t,lines,highlights,2,lines[2],.Comment)
    source_highlight_test_kind(t,lines,highlights,3,"*/",.Comment)
    source_highlight_test_kind(t,lines,highlights,3,"worker",.Procedure)
    source_highlight_test_kind(t,lines,highlights,3,"proc",.Keyword)
    source_highlight_test_kind(t,lines,highlights,4,"`first line",.String)
    source_highlight_test_kind(t,lines,highlights,5,lines[5],.String)
    source_highlight_test_kind(t,lines,highlights,6,"last`",.String)
    source_highlight_test_kind(t,lines,highlights,7,"\"a\\\" // if 42\"",.String)
    source_highlight_test_kind(t,lines,highlights,8,"'λ'",.String)
}

@test
source_highlighting_recognizes_odin_declarations_calls_types_and_directives :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    source:="#+build windows\npackage demo\nRecord :: struct { value: i32 }\nhelper :: proc(value: i32) -> i32 {\n    return value + 0x2a\n}\nmain :: proc() {\n    record: Record\n    result := helper(7)\n    flag := true\n    pointer := nil\n    #assert(flag)\n}"
    lines,highlights:=source_highlight_lines(source,mem.dynamic_arena_allocator(&arena))
    source_highlight_test_coverage(t,lines,highlights)
    source_highlight_test_kind(t,lines,highlights,0,"#+build",.Directive)
    source_highlight_test_kind(t,lines,highlights,1,"package",.Keyword)
    source_highlight_test_kind(t,lines,highlights,2,"Record",.Type)
    source_highlight_test_kind(t,lines,highlights,2,"struct",.Keyword)
    source_highlight_test_kind(t,lines,highlights,2,"i32",.Type)
    source_highlight_test_kind(t,lines,highlights,3,"helper",.Procedure)
    source_highlight_test_kind(t,lines,highlights,4,"return",.Keyword)
    source_highlight_test_kind(t,lines,highlights,4,"+",.Operator)
    source_highlight_test_kind(t,lines,highlights,4,"0x2a",.Number)
    source_highlight_test_kind(t,lines,highlights,7,"record",.Text)
    source_highlight_test_kind(t,lines,highlights,7,"Record",.Type)
    source_highlight_test_kind(t,lines,highlights,8,"helper",.Procedure)
    source_highlight_test_kind(t,lines,highlights,8,"7",.Number)
    source_highlight_test_kind(t,lines,highlights,9,"true",.Constant)
    source_highlight_test_kind(t,lines,highlights,10,"nil",.Constant)
    source_highlight_test_kind(t,lines,highlights,11,"#assert",.Directive)
}

@test
source_highlighting_accepts_incomplete_source_and_utf8_fragments :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    allocator:=mem.dynamic_arena_allocator(&arena)
    for source in ([]string{"\"héllo\"","\"\"\"first\nif 42 // text\nlast\"\"\"","\"unterminated héllo\n","/* unclosed\nif 42 /* nested */","","\n\n"}) {
        lines,highlights:=source_highlight_lines(source,allocator)
        source_highlight_test_coverage(t,lines,highlights)
        if source=="" || source=="\n\n" { continue }
        expected:Source_Highlight_Kind=.String
        if strings.has_prefix(source,"/*") { expected=.Comment }
        for line,index in lines { if line!="" { source_highlight_test_kind(t,lines,highlights,index,line,expected) } }
    }
}
