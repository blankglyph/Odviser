package main

import "core:fmt"
import "core:math"
import "core:mem"
import "base:runtime"
import "core:path/filepath"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

SOURCE_VIEW_LINE_HEIGHT :: i32(22)
SOURCE_VIEW_FONT_TAG :: uintptr(1000)
HEADING_FONT_TAG :: uintptr(1001)
EMPHASIS_FONT_TAG :: uintptr(1002)
ITALIC_FONT_TAG :: uintptr(1003)
BOLD_ITALIC_FONT_TAG :: uintptr(1004)
TITLE_FONT_TAG :: uintptr(1005)
SUBTITLE_FONT_TAG :: uintptr(1006)
source_font:gfx.Font
italic_font,bold_italic_font:gfx.Font

ui_font_face :: proc(font:ui.Font) -> gfx.Font {
    switch uintptr(font) {
    case SOURCE_VIEW_FONT_TAG: return source_font
    case HEADING_FONT_TAG,EMPHASIS_FONT_TAG,TITLE_FONT_TAG,SUBTITLE_FONT_TAG: return heading_font
    case ITALIC_FONT_TAG: return italic_font
    case BOLD_ITALIC_FONT_TAG: return bold_italic_font
    }
    return ui_font
}

set_source_view_content :: proc(a:^Editor,content:Source_Content,rebuild:=false) {
    a.source_links.ready=false
    a.source_memory={}
    same_source:=!rebuild && a.source_view_content.available==content.available && a.source_view_content.file==content.file && a.source_view_content.text==content.text && a.source_view_content.first_line==content.first_line && a.source_view_content.whole_file==content.whole_file
    if same_source && content.available {
        // Keep the shared document: the outline and history borrow its text.
        a.source_view_content.declaration_kind=content.declaration_kind
        if content.title!=a.source_view_content.title { a.source_view_content.title=strings.clone(content.title,source_buffer_allocator(a.source_document_buffer)) }
    } else {
        // Copy from content before releasing the old document; content may
        // point into it. A whole file shares the text buffer that read it.
        document:Source_Document; document.source_view_content=content
        document.awaiting_index=content.available && a.catalog==nil && (e.ld_source_path(content.file) || e.asm_source_path(content.file) || c_source_path(content.file))
        next:^Source_Buffer
        if content.available {
            parent:^Source_Buffer; if source_text_within(a.source_text,content.text) { parent=a.source_text_buffer }
            next=source_buffer_new(parent); allocator:=source_buffer_allocator(next)
            document.source_view_content.file=strings.clone(content.file,allocator)
            document.source_view_content.title=strings.clone(content.title,allocator)
            if parent==nil { document.source_view_content.text=strings.clone(content.text,allocator) }
            if e.markdown_path(content.file) {
                text:=document.source_view_content.text
                document.source_view_lines,document.source_view_highlights=source_token_lines(text,nil,allocator)
                document.markdown=highlighted_markdown(text,allocator)
            } else if e.ld_source_path(content.file) {
                document.source_view_lines,document.source_view_highlights=ld_highlight_lines(e.ld_source(a.catalog,content.file),document.source_view_content.text,allocator)
            } else if e.asm_source_path(content.file) {
                document.source_view_lines,document.source_view_highlights=asm_highlight_lines(e.asm_source(a.catalog,content.file),document.source_view_content.text,allocator)
            } else if src:=e.c_source(a.catalog,content.file); src!=nil || c_source_path(content.file) {
                document.source_view_lines,document.source_view_highlights=c_highlight_lines(src,document.source_view_content.text,allocator)
            } else {
                document.source_view_lines,document.source_view_highlights=source_highlight_lines(document.source_view_content.text,allocator)
            }
        } else {
            // Empty selections keep only their labels, without a buffer each.
            session:=mem.dynamic_arena_allocator(&a.session_arena)
            document.source_view_content.file=strings.clone(content.file,session)
            document.source_view_content.title=strings.clone(content.title,session)
            document.source_view_content.text=""
        }
        a.source_document=document
        source_buffer_release(&a.source_document_buffer); a.source_document_buffer=next
        a.source_view_width=0; a.source_view_measured=false
        a.source_find.dirty=true
        if content.available && !e.markdown_path(content.file) { source_view_measure(a) }
    }
    a.source_view_reset_scroll=true; a.source_view_start_line=0; a.source_view_reveal_offset=0
    if !same_source { a.source_view_target_line=0; source_outline_rebuild(a) }
    else if a.source_outline.excluded!=(editor_source_exclusion(a,content.file)!=.None) { source_outline_rebuild(a) }
}

source_view_measure :: proc(a:^Editor) {
    if a.ui.text_width==nil || source_font==nil { return }
    scale:=gfx.display_scale()
    if a.source_view_measured && a.source_view_scale==scale { return }
    started:=profile_navigation_work_start(a)
    defer profile_navigation_work_end(a,.Source_Measure,started)
    a.source_view_scale=scale; a.source_view_width=0
    for line,index in a.source_view_lines {
        x:=f32(0)
        for &span in a.source_view_highlights[index] {
            span.x=x
            span.width=gfx.measure(source_font,line[span.start:span.end],16).x
            x+=span.width
        }
        // The view draws each highlighted span separately. Its horizontal
        // extent is the sum of those same advances, including whitespace.
        a.source_view_width=max(a.source_view_width,i32(math.ceil(x)))
    }
    a.source_view_measured=true
}

ensure_source_links :: proc(a:^Editor) {
    if e.markdown_path(a.source_view_content.file) { return }
    links:=&a.source_links
    if a.catalog!=nil && (!a.catalog.syntax_pending || a.catalog.syntax_store!=nil) && (!links.ready || links.catalog!=a.catalog || links.include_inactive!=a.show_inactive) {
        if links.targets==nil { links.targets=make(map[int]Source_Definition,runtime.default_context().allocator) }
        clear(&links.targets)
        started:=profile_navigation_work_start(a)
        build_source_links(a.catalog,a.source_view_content,&links.targets,a.show_inactive)
        profile_navigation_work_end(a,.Source_Links,started)
        links.catalog=a.catalog; links.include_inactive=a.show_inactive; links.ready=true
    }
}

source_view_ui :: proc(a:^Editor,shortcuts:=true) {
    a.source_links.hovered=false
    if a.view_mode!=.Source { return }
    if directory_view_active(a) { directory_view_ui(a); return }
    markdown:=a.source_view_content.available && e.markdown_path(a.source_view_content.file)
    if markdown && !a.markdown_raw {
        if shortcuts && a.popup==.None && ((gfx.key_pressed(.F) && gfx.key_press_modifiers(.F).ctrl) ||
            (gfx.key_pressed(.F3) && a.source_find.query.length>0)) {
            markdown_switch_mode(a,true)
        } else { markdown_source_ui(a); return }
    }
    source_view_measure(a)
    ctx:=&a.ui; content:=a.source_view_content
    font:=ui.Font(SOURCE_VIEW_FONT_TAG)
    gutter:=i32(60)
    if content.available { gutter=max(gutter,ctx.text_width(font,fmt.tprintf("%d",content.last_line))+20) }
    size:=ui.Vec2{a.source_view_width+gutter+16,i32(len(a.source_view_lines))*SOURCE_VIEW_LINE_HEIGHT}
    cnt:=ui.get_container(ctx,"Source view"); cnt.content_size=size
    workspace:=a.graph_workspace
    reveal_find:=false
    if content.available {
        anchor:=a.source_view_start_line if a.source_view_reset_scroll else max(0,int(cnt.scroll.y/SOURCE_VIEW_LINE_HEIGHT))
        reveal_find=source_find_controls(a,workspace,anchor,shortcuts)
        if a.source_find.open {
            height:=min(workspace.height,SOURCE_FIND_HEIGHT)
            workspace.y+=height; workspace.height-=height
        }
    }
    padding:=ctx.style.padding
    viewport:=ui.scrollable_body(widget_rect(workspace),size+ui.Vec2{2*padding,2*padding},ctx.style.scrollbar_size)
    if a.source_view_reset_scroll {
        if ctx.autoscroll.target==cnt { ctx.autoscroll={} }
        cnt.scroll={0,i32(a.source_view_start_line)*SOURCE_VIEW_LINE_HEIGHT}
        if a.source_view_reveal_offset>0 {
            target:=a.source_view_target_line-content.first_line
            if target>=0 && target<len(a.source_view_highlights) {
                available:=viewport.w-gutter-2*padding
                for span in a.source_view_highlights[target] { if span.token_offset==a.source_view_reveal_offset {
                    if i32(span.x+span.width)>available { cnt.scroll.x=max(0,i32(span.x)-max(0,available)/4) }
                    break
                } }
            }
            a.source_view_reveal_offset=0
        }
        a.source_view_reset_scroll=false
    }
    memory_active:=state_page(a)==nil && source_memory_active(a)
    v:=&a.memory_view
    if memory_active && a.source_memory.verified && v.reveal_source && v.cursor<len(v.trace.steps) {
        v.reveal_source=false
        span:=source_memory_span(v.trace.steps[v.cursor])
        offset:=span.offset-content.first_offset
        if offset>=0 && offset<len(content.text) {
            index:=source_line_at_offset(content.text,offset)-1
            top:=i32(index)*SOURCE_VIEW_LINE_HEIGHT+ctx.style.padding
            if top<cnt.scroll.y || top+SOURCE_VIEW_LINE_HEIGHT>cnt.scroll.y+viewport.h {
                cnt.scroll.y=max(0,top-2*SOURCE_VIEW_LINE_HEIGHT)
            }
            width:=max(1,viewport.w-gutter-2*ctx.style.padding)
            for token in a.source_view_highlights[index] {
                if offset<token.offset || offset>=token.end_offset { continue }
                if i32(token.x)<cnt.scroll.x || i32(token.x+token.width)>cnt.scroll.x+width {
                    cnt.scroll.x=max(0,i32(token.x)-width/4)
                }
                break
            }
        }
    }
    if reveal_find { source_find_reveal(a,cnt,viewport,gutter) }
    if !panel(ctx,"Source view",workspace,true,background=.BASE) { return }
    defer { ui.end_window(ctx); cnt.content_size=size }
    source_history_record(a,cnt.scroll)
    if !content.available {
        row(ctx,44); ui.text(ctx,"Select a file to read its source, or a declaration to read just that part of the code.")
        return
    }
    body:=cnt.body; layout:=ui.get_layout(ctx).body
    first:=max(0,int((cnt.scroll.y-ctx.style.padding)/SOURCE_VIEW_LINE_HEIGHT))
    last:=min(len(a.source_view_lines),first+int(body.h/SOURCE_VIEW_LINE_HEIGHT)+3)
    // Draw only visible rows, with a fixed gutter and unclipped source width.
    ui.draw_rect(ctx,{body.x,body.y,gutter,body.h},ctx.style.colors[.WINDOW_BG])
    ui.draw_rect(ctx,{body.x+gutter-1,body.y,1,body.h},ctx.style.colors[.BORDER])
    code_clip:=ui.Rect{body.x+gutter,body.y,max(0,body.w-gutter),body.h}
    interactive:=a.popup==.None && a.splitter==.None && ctx.autoscroll.target==nil && ctx.scrollbar.id==0
    definitions:=interactive && !markdown && a.definition_links_enabled
    ctrl_click:=.CTRL in ctx.key_down_bits || .LEFT in ctx.mouse_pressed_bits && gfx.mouse_press_modifiers(.LEFT).ctrl
    memory_input:=interactive && memory_active && !ctrl_click
    links:=&a.source_links
    context_click:=interactive && !markdown && .RIGHT in ctx.mouse_released_bits && ui.hot(ctx,body)
    select_click:=interactive && !markdown && !memory_active && content.whole_file && ui.released_over(ctx,body) && ui.contains(body,ctx.press_point)
    symbol_offset,symbol_line,symbol_word:= -1,0,""
    if definitions || context_click { ensure_source_links(a) }
    marks:[]Source_Memory_Mark
    if memory_active && a.source_memory.verified && first<last {
        start,end:=len(content.text),0
        for spans in a.source_view_highlights[first:last] {
            if len(spans)==0 { continue }
            start=min(start,spans[0].offset); end=spans[len(spans)-1].end_offset
        }
        if start<end { marks=source_memory_marks(v,content.first_offset+start,content.first_offset+end) }
    }
    hovered,clicked:Source_Definition
    memory_clicked:=Source_Memory_Mark{step= -1}; memory_focus:= -1
    find:=&a.source_find
    match_index:=source_find_at_line(find.matches[:],first) if find.open else len(find.matches)
    for index in first..<last {
        y:=layout.y+i32(index)*SOURCE_VIEW_LINE_HEIGHT+2
        if content.first_line+index==a.source_view_target_line {
            ui.draw_rect(ctx,{body.x,y-2,body.w,SOURCE_VIEW_LINE_HEIGHT},ctx.style.colors[.SELECTION_BG])
        }
        if context_click || select_click {
            point:=ctx.mouse_pos if context_click else ctx.release_point
            if point.y>=y-2 && point.y<y-2+SOURCE_VIEW_LINE_HEIGHT { symbol_line=content.first_line+index }
        }
        number:=fmt.tprintf("%d",content.first_line+index)
        ui.draw_text(ctx,font,number,{body.x+gutter-10-ctx.text_width(font,number),y},ctx.style.colors[.SECONDARY_TEXT])
        ui.push_clip_rect(ctx,code_clip)
        line:=a.source_view_lines[index]
        for span in a.source_view_highlights[index] {
            x:=layout.x+gutter+i32(span.x)
            if x>code_clip.x+code_clip.w || f32(x)+span.width<f32(code_clip.x) { continue }
            rect:=ui.Rect{x,y-2,max(1,i32(span.x+span.width)-i32(span.x)),SOURCE_VIEW_LINE_HEIGHT}
            check_input:=memory_input || definitions && span.token_offset>0
            hot,pressed,released:=check_input && ui.hot(ctx,rect),check_input && ui.pressed_over(ctx,rect),check_input && ui.released_over(ctx,rect)
            offset:=content.first_offset+span.offset
            if context_click && ui.hot(ctx,rect) || select_click && ui.released_over(ctx,rect) {
                symbol_offset=offset
                if span.token_offset>0 { symbol_word=line[span.start:span.end] }
            }
            link_id:=ui.Id(0)
            if definitions && span.token_offset>0 && (hot || pressed || released) { link_id=ui.get_id(ctx,uintptr(offset+1)) }
            memory_handled:=false
            if memory_active && span.kind!=.Comment && strings.trim_space(line[span.start:span.end])!="" {
                hit,event,selected:=source_memory_hit(v,marks,offset,content.first_offset+span.end_offset)
                if selected { ui.draw_rect(ctx,rect,ctx.style.colors[.SELECTION_BG]) }
                if memory_input && (hot || pressed || released) && !(released && link_id!=0 && ctx.active==link_id) {
                    entry:^e.Catalog_Entry
                    if hit.step<0 { entry=source_memory_entry_at(a,offset) }
                    if hit.step>=0 || entry!=nil && entry!=v.source_entry {
                        id:=ui.get_id(ctx,fmt.tprintf("memory:%d",offset))
                        if pressed { ctx.active=id }
                        if ctx.active==id && released { memory_clicked=hit; memory_focus=offset }
                        if hot { links.hovered=true; ui.draw_rect(ctx,rect,ctx.style.colors[.BASE_HOVER]) }
                        memory_handled=true
                    }
                }
                if mark,ok:=event.?; ok {
                    ui.draw_rect(ctx,{x,rect.y+rect.h-2,rect.w,2},source_memory_color(mark,ctx))
                }
            }
            // Two calls can share a line. Mark the exact token opened from the graph.
            if content.first_line+index==a.source_view_target_line && a.source_location.file==content.file &&
               span.token_offset>0 && offset==a.source_location.offset && !memory_active {
                ui.draw_rect(ctx,{x,y+SOURCE_VIEW_LINE_HEIGHT-4,max(1,i32(span.width)),2},ctx.style.colors[.ACCENT])
            }
            if definitions && !memory_handled && span.token_offset>0 && (hot || pressed || released) {
                if dest,ok:=links.targets[offset]; ok {
                    if pressed { ctx.active=link_id; links.open_in_tab=ctrl_click }
                    if ctx.active==link_id && released { clicked=dest }
                    if hot {
                        hovered=dest
                        ui.draw_rect(ctx,rect,{46,72,88,255})
                        ui.draw_rect(ctx,{x,rect.y+rect.h-2,rect.w,1},ctx.style.colors[.ACCENT])
                    }
                }
            }
            if match_index<len(find.matches) { source_find_draw_span(ctx,find,&match_index,index,line,span,layout.x+gutter,y) }
            ui.draw_text(ctx,font,line[span.start:span.end],{x,y},source_highlight_color(span.kind))
        }
        ui.pop_clip_rect(ctx)
    }
    if context_click { source_symbol_pointer(a,symbol_line,symbol_offset,symbol_word,true) }
    else if memory_focus>=0 {
        if memory_clicked.step>=0 { memory_jump(a,memory_clicked.step,memory_clicked.track,reveal_source=false) }
        else { source_memory_focus(a,memory_focus,select_step=true) }
        a.source_side_tab=.Inspector
    } else if clicked.source.file!="" {
        if links.open_in_tab { a.tabs.request={kind=.Definition,definition=clicked} } else { source_follow_definition(a,clicked) }
    }
    else if select_click { source_symbol_pointer(a,symbol_line,symbol_offset,symbol_word,false) }
    else if hovered.source.file!="" { links.hovered=true; source_definition_tooltip(a,body,hovered) }
}

source_follow_definition :: proc(a:^Editor,d:Source_Definition,new_tab:=false) -> bool {
    if a.catalog==nil || d.source.file=="" { return false }
    expected,ok:=indexed_source_text(a.catalog,d)
    stale :: "The source has changed. Refresh the index to follow this link."
    if !ok || d.source.offset<0 || d.source.offset>=len(expected) { a.status=stale; return false }
    // Validate the actual bytes once, before replacing the current document
    // or creating a tab. Never replay an offset against a newer file.
    buffer:=source_buffer_new()
    data,err:=read_navigation_source(d.source.file,source_buffer_allocator(buffer),a.persistence.owner)
    if err!="" || string(data)!=expected {
        source_buffer_release(&buffer)
        a.status=err if err!="" else stale
        return false
    }
    if new_tab { new_editor_tab(a) }
    _=begin_catalog_selection(a,.Source,nil,true)
    if a.source_view_content.whole_file && a.source_view_content.file==d.source.file && a.source_view_content.text==expected && a.source_text==expected {
        // The history already owns this document. Keep sharing it for
        // same-file jumps after validating the copy on disk.
        source_buffer_release(&buffer)
        select_source_file_identity(a,d.source.file)
    } else {
        install_source_file(a,d.source,buffer,data,false)
    }
    a.catalog_reveal_workspace=true
    source_reveal_location(a,d.source)
    a.source_outline.show_bindings=false
    a.source_outline.selected=0
    for symbol,index in a.source_outline.symbols {
        if symbol.source.offset==d.source.offset && symbol.name==d.name {
            a.source_outline.selected=index+1
            if symbol.parent>=0 { a.source_outline.symbols[symbol.parent].collapsed=false }
            break
        }
    }
    return true
}

source_reveal_location :: proc(a:^Editor,source:e.Source_Location,exact:=true) {
    line:=clamp(source.line,1,max(1,a.source_view_content.last_line))
    a.source_view_target_line=line
    a.source_view_reveal_offset=source.offset+1 if exact else 0
    a.source_view_start_line=max(0,line-3); a.source_view_reset_scroll=true
    a.source_location=source; a.source_location.file=a.source_view_content.file
    source_preview(a,a.source_view_start_line)
    if exact { source_memory_focus(a,source.offset) }
    else { a.source_location.offset= -1; a.source_location.end_offset=0; a.source_memory={} }
}

source_definition_tooltip :: proc(a:^Editor,body:ui.Rect,d:Source_Definition) {
    context.allocator=context.temp_allocator
    ctx:=&a.ui
    relative,ok:=e.relative_path(a.root,d.source.file)
    if !ok { relative=d.source.file }
    // A full type or local initializer can fill many lines. Show its declaration
    // header and first documentation line above the destination.
    first_line :: proc(s:string) -> string {
        s:=strings.trim_space(s)
        if end:=strings.index(s,"\n"); end>=0 { s=s[:end] }
        return strings.trim_space(s)
    }
    title:=fmt.tprintf("%s  ·  %s",d.kind,d.name)
    detail:=first_line(d.detail)
    doc:=strings.trim_space(strings.trim_left(first_line(d.docs),"/ *"))
    location:=fmt.tprintf("%s:%d",relative,d.source.line)
    font:=ctx.style.font
    width:=min(body.w,560)
    if ctx.text_width(font,location)>width-16 { location=fmt.tprintf("%s:%d",filepath.base(d.source.file),d.source.line) }
    lines:=[4]string{title,detail,doc,location}
    widest,count:=i32(0),i32(0)
    for line in lines { if line!="" { widest=max(widest,ctx.text_width(font,line)); count+=1 } }
    width=min(width,widest+16)
    pitch:=ctx.text_height(font)+4
    height:=min(body.h,pitch*count+10)
    x:=clamp(ctx.mouse_pos.x+12,body.x,body.x+body.w-width)
    y:=ctx.mouse_pos.y+20
    if y+height>body.y+body.h { y=max(body.y,ctx.mouse_pos.y-height-8) }
    box:=ui.Rect{x,y,width,height}
    ui.draw_rect(ctx,box,ctx.style.colors[.PANEL_BG]); ui.draw_box(ctx,box,ctx.style.colors[.ACCENT])
    ui.push_clip_rect(ctx,box); defer ui.pop_clip_rect(ctx)
    y+=5
    for line,i in lines {
        if line=="" { continue }
        color:=ctx.style.colors[.TEXT]; if i==0 { color=ctx.style.colors[.ACCENT] }
        ui.draw_text(ctx,font,fit_text(line,f32(width-16),ui_font_size(font)),{x+8,y},color); y+=pitch
    }
}
