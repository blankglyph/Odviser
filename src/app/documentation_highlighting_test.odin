package main

import "core:strings"
import "core:testing"
import ui "../ui"

@test
documentation_highlights_standalone_fragments :: proc(t:^testing.T) {
    Check :: struct { line:int, fragment:string, kind:Source_Highlight_Kind }
    Case :: struct { languages:[]string, source:string, checks:[]Check }
    for example in ([]Case{
        {{"odin","ODIN"},"sum :: proc(x: int) {\n    /* unfinished\n    return 3",
            {{0,"sum",.Procedure},{0,"proc",.Keyword},{0,"int",.Type},{2,"return 3",.Comment}}},
        {{"asm","nasm"},"section .text\n.loop: MOV rax, 0x2a ; ready\nmsg: db 'ok'",
            {{0,"section",.Directive},{1,".loop",.Procedure},{1,"MOV",.Keyword},{1,"rax",.Type},
             {1,"0x2a",.Number},{1,"; ready",.Comment},{2,"db",.Directive},{2,"'ok'",.String}}},
        {{"c","h"},"#define N 3\nstatic int add(int n) {\n  /* one\ntwo */ return call(\"value\",",
            {{0,"#define",.Directive},{0,"3",.Number},{1,"static",.Keyword},{1,"int",.Type},{1,"add",.Procedure},
             {3,"two */",.Comment},{3,"return",.Keyword},{3,"call",.Procedure},{3,"\"value\"",.String}}},
        {{"ld"},"ENTRY(start)\nSECTIONS { .text : { base = ALIGN(16);",
            {{0,"ENTRY",.Keyword},{0,"start",.Procedure},{1,".text",.Type},{1,"base",.Constant},{1,"16",.Number}}},
        {{"python","py"},"def convert(x: int = 2): # draft\n    s = '''λ\n# literal'''\n    return f'{x}' if True else None",
            {{0,"def",.Keyword},{0,"convert",.Procedure},{0,"int",.Type},{0,"2",.Number},{0,"# draft",.Comment},
             {2,"# literal'''",.String},{3,"return",.Keyword},{3,"f'{x}'",.String},{3,"True",.Constant},{3,"None",.Constant}}},
        {{"json","JSON"},"{\"data\": [true, false, null, -3.25e+2, \"a\\\"b\", \"partial",
            {{0,"\"data\"",.Type},{0,"true",.Constant},{0,"false",.Constant},{0,"null",.Constant},
             {0,"-3.25e+2",.Number},{0,"\"a\\\"b\"",.String},{0,"\"partial",.String}}},
        {{"bash","sh"},"#!/bin/sh\nexport COUNT=3\nif test $COUNT; then\n    echo '# literal' ${name} # note",
            {{0,"#!/bin/sh",.Comment},{1,"export",.Directive},{1,"3",.Number},{2,"if",.Keyword},
             {2,"$COUNT",.Constant},{3,"echo",.Procedure},{3,"'# literal'",.String},{3,"${name}",.Constant},{3,"# note",.Comment}}},
    }) {
        lines:=strings.split(example.source,"\n",context.temp_allocator)
        for language in example.languages {
            spans:=documentation_highlights(language,lines)
            if !testing.expect(t,len(spans)==len(lines),language) { continue }
            source_highlight_test_coverage(t,lines,spans)
            for check in example.checks {
                source_highlight_test_kind(t,lines,spans,check.line,check.fragment,check.kind)
            }
        }
    }
}

@test
documentation_incomplete_tokens_keep_every_display_byte :: proc(t:^testing.T) {
    for example in ([]struct { language,source:string }{
        {"odin","call :: proc() {\n    x := `λ\nline` /* nested /* quote */ */"},
        {"asm",".loop: mov [rax + 42], rcx\n    db 'héllo' ; note"},
        {"c","const char *s = \"a\\\"b\"; /* block\ncomment */"},
        {"ld","SECTIONS {\n  .data : { *(.data) }\n  ASSERT(size, \"small\")"},
        {"python","if x:\n    return \"\"\"two\nlines\"\"\" # comment"},
        {"json","{\"value\": \"λ\\u1234\", \"n\": -2.4e-12}"},
        {"sh","echo ${name} $1 '$#' \"a\\\"b\" && exit $?"},
    }) {
        for _,end in example.source {
            lines:=strings.split(example.source[:end],"\n",context.temp_allocator)
            spans:=documentation_highlights(example.language,lines)
            source_highlight_test_coverage(t,lines,spans)
        }
    }
}

@test
documentation_preview_reuses_only_matching_text_and_falls_back_to_plain_code :: proc(t:^testing.T) {
    preview:Documentation_Preview
    defer source_buffer_release(&preview.buffer)
    value:="~~~  Py extra\r\n\treturn 42  \r\n~~~\r\n```xyz\nreturn 42\n```\n~~~\nreturn 42\n~~~\n```odin\n```"
    doc:=documentation_markdown(&preview,value)
    if !testing.expect_value(t,len(doc.fences),4) { return }
    testing.expect_value(t,doc.lines[1],"    return 42  ")
    testing.expect_value(t,doc.fences[0].language,"Py")
    spans:=doc.fences[0].colors[0]
    testing.expect_value(t,spans[1],ui.Markdown_Code_Span{10,source_highlight_color(.Keyword)})
    for fence in doc.fences[1:] { testing.expect_value(t,len(fence.colors),0) }
    same:=documentation_markdown(&preview,strings.clone(value,context.temp_allocator))
    testing.expect(t,raw_data(same.fences[0].colors[0])==raw_data(spans))
    changed:=documentation_markdown(&preview,"```odin\nreturn true")
    testing.expect_value(t,changed.fences[0].colors[0][2].color,source_highlight_color(.Constant))
    plain:=documentation_markdown(&preview,"```text\nreturn true")
    testing.expect_value(t,len(plain.fences[0].colors),0)
}
