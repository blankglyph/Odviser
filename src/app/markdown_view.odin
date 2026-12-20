package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

cached_markdown_layout :: proc(ctx:^ui.Context,owner:^Source_Buffer,doc:ui.Markdown_Document,width:i32,viewport:^ui.Container) -> ^ui.Markdown_Layout {
    if owner.markdown_layout==nil {
        allocator:=source_buffer_allocator(owner)
        owner.markdown_layout=new(ui.Markdown_Layout,allocator)
        when EXTENDED_MERMAID {
            owner.markdown_layout.figures=make([]ui.Markdown_Figure,len(doc.fences),allocator)
        }
    } else {
        when EXTENDED_MERMAID { service_diagrams(ctx,owner.markdown_layout,doc,viewport) }
    }
    fonts:=ui.Markdown_Fonts{
        fit=proc(font:ui.Font,text:string,width:i32) -> int {
            return gfx.measure_prefix(ui_font_face(font),text,f32(ui_font_size(font)),width)
        },
        title=ui.Font(TITLE_FONT_TAG),subtitle=ui.Font(SUBTITLE_FONT_TAG),code=ui.Font(SOURCE_VIEW_FONT_TAG),
        italic=ui.Font(ITALIC_FONT_TAG),bold_italic=ui.Font(BOLD_ITALIC_FONT_TAG),
    }
    ui.markdown_layout(ctx,owner.markdown_layout,doc,fonts,width,gfx.display_scale(),runtime.heap_allocator())
    return owner.markdown_layout
}

// Use the same ATX and setext rules as Read mode, skipping fenced examples.
// Heading locations always refer to the original bytes, before tab expansion.
markdown_outline :: proc(a:^Editor,allocator:mem.Allocator) {
    context.allocator=allocator
    outline:=&a.source_outline
    lines,fences:=a.markdown.lines,a.markdown.fences
    levels:[7]int
    offset:=0
    raw:=a.source_view_content.text
    for line,i in lines {
        start:=offset
        n:=strings.index_byte(raw[start:],'\n')
        offset=start+n+1 if n>=0 else len(raw)
        if len(fences)>0 {
            if i==fences[0].end { fences=fences[1:]; continue }
            if i>=fences[0].start-1 { continue }
        }
        value:=strings.trim_space(line)
        if ui.markdown_rule(value) { continue }
        name,level,_:=ui.markdown_heading(value,lines,i)
        if level==0 || name=="" { continue }
        label:=strings.builder_make(context.temp_allocator)
        for span in ui.markdown_spans(name) {
            strings.write_string(&label,span.text)
        }
        parent:= -1
        for j:=level-1; j>0; j-=1 {
            if levels[j]>0 { parent=levels[j]-1; break }
        }
        if parent>=0 { outline.symbols[parent].child_count+=1 }
        loc:=e.Source_Location{file=a.source_view_content.file,line=i+1,offset=start,end_offset=offset}
        append(&outline.symbols,Source_Outline_Symbol{name=strings.clone(strings.to_string(label)),kind=fmt.aprintf("Heading %d",level),
            source=loc,parent=parent})
        levels[level]=len(outline.symbols)
        for j:=level+1; j<len(levels); j+=1 { levels[j]=0 }
    }
}

// Preserve the top source line when switching between line numbers and a
// wrapped page. The Source history keeps the mode with its pixel scroll.
markdown_switch_mode :: proc(a:^Editor,raw:bool) {
    if raw==a.markdown_raw { return }
    y:=ui.get_container(&a.ui,"Source view").scroll.y
    if !a.source_view_reset_scroll {
        if raw {
            if layout:=a.source_document_buffer.markdown_layout; layout!=nil {
                line:=0
                for line+1<len(layout.line_y) && layout.line_y[line+1]<=y { line+=1 }
                a.source_view_start_line=line
            }
        } else { a.source_view_start_line=int(y/SOURCE_VIEW_LINE_HEIGHT) }
    }
    a.markdown_raw=raw
    a.source_view_reset_scroll=true
    a.source_find.open=false; a.source_find.focus=false
}

markdown_source_ui :: proc(a:^Editor) {
    ctx:=&a.ui
    cnt:=ui.get_container(ctx,"Source view")
    // Reserve a scrollbar gutter up front so opening a long file doesn't
    // immediately cause a second full layout on the following frame.
    width:=max(1,i32(a.graph_workspace.width)-2*ctx.style.padding-ctx.style.scrollbar_size)
    layout:=cached_markdown_layout(ctx,a.source_document_buffer,a.markdown,width,cnt)
    cnt.content_size=layout.extent
    if a.source_view_reset_scroll {
        if ctx.autoscroll.target==cnt { ctx.autoscroll={} }
        cnt.scroll={}
        if line:=a.source_view_start_line; line>0 && line<len(layout.line_y) { cnt.scroll.y=layout.line_y[line] }
        a.source_view_reset_scroll=false
    }
    if !panel(ctx,"Source view",a.graph_workspace,true,background=.PANEL_BG) { return }
    source_history_record(a,cnt.scroll)
    interactive:=a.popup==.None && a.splitter==.None && ctx.autoscroll.target==nil && ctx.scrollbar.id==0
    hover,click:=ui.markdown_draw(ctx,layout,interactive)
    ui.end_window(ctx)
    a.source_links.hovered=hover!=""
    if click!="" { follow_markdown_link(a,click,.CTRL in ctx.key_down_bits) }
}

// A reload is local to this tab. Failed reads leave the existing page intact.
reload_markdown :: proc(a:^Editor) {
    content:=a.source_view_content
    if !content.available || !e.markdown_path(content.file) { return }
    buffer:=source_buffer_new()
    data,err:=read_navigation_source(content.file,source_buffer_allocator(buffer),a.persistence.owner)
    if err!="" || string(data)==content.text {
        source_buffer_release(&buffer)
        a.status=err if err!="" else "Markdown is up to date."
        return
    }
    raw:=a.markdown_raw
    install_source_file(a,{file=content.file,line=1},buffer,data,false)
    a.markdown_raw=raw
    a.source_view_reset_scroll=false
    a.status="Markdown reloaded."
}
