package main

import "core:strings"
import "core:mem"
import e "../engine"
import ui "../ui"

// Only the most recent Read preview is retained. Its copy of the Markdown
// survives project compaction, and its colors are independent of panel width.
Documentation_Preview :: struct {
    buffer:^Source_Buffer,
    value:string,
    document:ui.Markdown_Document,
}

documentation_markdown :: proc(preview:^Documentation_Preview,value:string) -> ui.Markdown_Document {
    if preview.value==value { return preview.document }
    source_buffer_release(&preview.buffer)
    preview.buffer=source_buffer_new()
    allocator:=source_buffer_allocator(preview.buffer)
    preview.value=strings.clone(value,allocator)
    preview.document=highlighted_markdown(preview.value,allocator)
    return preview.document
}

highlighted_markdown :: proc(value:string,allocator:mem.Allocator) -> ui.Markdown_Document {
    document:=ui.markdown_parse(value,allocator)
    for &fence in document.fences {
        if fence.start==fence.end || fence.language=="" { continue }
        lines:=document.lines[fence.start:fence.end]
        spans:=documentation_highlights(fence.language,lines)
        if len(spans)==0 { continue }
        fence.colors=make([][]ui.Markdown_Code_Span,len(spans),allocator)
        for row,i in spans {
            colors:=make([]ui.Markdown_Code_Span,len(row),allocator)
            for span,j in row { colors[j]={span.end,source_highlight_color(span.kind)} }
            fence.colors[i]=colors
        }
    }
    return document
}

// Scan a whole fence so comments and strings can span lines. All source
// tokens and navigation-specific span data are scratch, even on a cache miss.
documentation_highlights :: proc(language:string,lines:[]string) -> [][]Source_Highlight_Span {
    context.allocator=context.temp_allocator
    text:=strings.join(lines,"\n")
    spans:[][]Source_Highlight_Span
    switch strings.to_lower(language) {
    case "odin":
        _,spans=source_highlight_lines(text)
    case "asm","nasm":
        src:=e.Asm_Source{text=text}
        scan:=e.Asm_Scan{src=&src}
        e.asm_scan(&scan)
        _,spans=asm_highlight_lines(&src,text,context.allocator)
    case "ld":
        src:=e.LD_Source{text=text}
        e.ld_scan(nil,&src)
        _,spans=ld_highlight_lines(&src,text,context.allocator)
    case "c","h":
        src:=e.C_Source{text=text}
        c_snippet_tokens(&src)
        _,spans=c_highlight_lines(&src,text,context.allocator)
    case "python","py":
        _,spans=source_token_lines(text,python_snippet_tokens(text),context.allocator)
    case "json":
        _,spans=source_token_lines(text,json_snippet_tokens(text),context.allocator)
    case "bash","sh":
        _,spans=source_token_lines(text,shell_snippet_tokens(text),context.allocator)
    }
    return spans
}
