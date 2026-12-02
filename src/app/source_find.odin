package main

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:unicode"
import "core:unicode/utf8"
import gfx "../desktop"
import ui "../ui"

SOURCE_FIND_HEIGHT :: f32(38)
SOURCE_FIND_MATCH :: ui.Color{82,60,29,255}
SOURCE_FIND_CURRENT :: ui.Color{33,89,84,255}

Source_Find_Match :: struct {
    line,start,end:int, // Byte offsets in the displayed line, after tab expansion.
}

Source_Find :: struct {
    query:Text_Buffer,
    matches:[dynamic]Source_Find_Match,
    current:int, // One-based, or zero when no match has been visited.
    open,focus,dirty:bool,
}

// Canonicalize Unicode simple case folds without converting the source or
// losing the original byte ranges needed for highlighting.
source_find_fold :: proc(ch:rune) -> rune {
    if ch<128 {
        if ch>='a' && ch<='z' { return ch-('a'-'A') }
        return ch
    }
    current:=ch
    for {
        next:=unicode.simple_fold(current)
        if next<=current { return next }
        current=next
    }
}

source_find_match_end :: proc(line:string,start:int,query:[]rune) -> int {
    end:=start
    for wanted in query {
        if end>=len(line) { return -1 }
        ch,width:=utf8.decode_rune(line[end:])
        if source_find_fold(ch)!=wanted { return -1 }
        end+=width
    }
    return end
}

source_find_refresh :: proc(find:^Source_Find,lines:[]string) {
    find.dirty=false; find.current=0
    clear(&find.matches)
    query:=make([dynamic]rune,allocator=context.temp_allocator)
    for ch in text_get(&find.query) { append(&query,source_find_fold(ch)) }
    defer delete(query)
    if len(query)==0 { return }
    if find.matches.allocator.procedure==nil {
        find.matches=make([dynamic]Source_Find_Match,allocator=runtime.heap_allocator())
    }
    for line,index in lines {
        next_start:=0
        for _,start in line {
            if start<next_start { continue }
            if end:=source_find_match_end(line,start,query[:]); end>start {
                append(&find.matches,Source_Find_Match{index,start,end})
                next_start=end
            }
        }
    }
}

source_find_at_line :: proc(matches:[]Source_Find_Match,line:int) -> int {
    index,_:=slice.binary_search_by(matches,line,proc(match:Source_Find_Match,line:int)->slice.Ordering {
        return .Less if match.line<line else .Greater if match.line>line else .Equal
    })
    return index
}

source_find_move :: proc(find:^Source_Find,step,anchor_line:int) -> bool {
    count:=len(find.matches)
    if count==0 { return false }
    next:=find.current-1+step
    if find.current==0 {
        next=source_find_at_line(find.matches[:],anchor_line)
        if step<0 { next-=1 }
    }
    find.current=(next+count)%count+1
    return true
}

// The bar has its own panel, so it stays visible as the source scrolls.
source_find_controls :: proc(a:^Editor,bounds:gfx.Rectangle,anchor_line:int,shortcuts:bool) -> bool {
    ctx:=&a.ui; find:=&a.source_find
    step:=0
    if shortcuts && a.popup==.None {
        mods:=gfx.key_press_modifiers(.F)
        if gfx.key_pressed(.F) && mods.ctrl && !mods.alt { find.open=true; find.focus=true }
        if gfx.key_pressed(.F3) && text_get(&find.query)!="" {
            find.open=true
            step=-1 if gfx.key_press_modifiers(.F3).shift else 1
        }
        if gfx.key_pressed(.ESCAPE) { find.open=false; find.focus=false; return false }
    }
    if !find.open { return false }
    area:=bounds; area.height=min(area.height,SOURCE_FIND_HEIGHT)
    if area.height<=0 || !panel(ctx,"Source find",area,background=.CHROME) { return false }
    defer ui.end_window(ctx)

    width:=ui.get_layout(ctx).body.w
    spacing:=ctx.style.spacing
    button_width:=min(28,max(1,width/7))
    count_width:=min(98,max(1,width/4))
    field_width:=max(1,width-count_width-3*button_width-4*spacing)
    ui.layout_row(ctx,{field_width,count_width,button_width,button_width,button_width},26)
    id:=ui.get_id(ctx,"Find source text")
    // The press that opened Find is outside the field. Focus it once that press has been handled.
    if find.focus && .LEFT not_in ctx.mouse_pressed_bits {
        ui.set_focus(ctx,id)
        if ctx.editor.id==u64(id) { ctx.editor.selection={find.query.length,0} }
        find.focus=false
    }
    if shortcuts && a.popup==.None && ctx.focus_id==id && (.RETURN in ctx.key_pressed_bits || gfx.key_pressed(.KP_ENTER)) {
        shift:=ctx.key_modifiers[.RETURN].shift if .RETURN in ctx.key_pressed_bits else gfx.key_press_modifiers(.KP_ENTER).shift
        step=-1 if shift else 1
        ctx.key_pressed_bits-={.RETURN}
    }
    hint:="Find in file" if a.source_view_content.whole_file else "Find in selection"
    edit:=ui.textbox_raw(ctx,find.query.bytes[:],&find.query.length,id,ui.layout_next(ctx),hint,leading_icon=.SEARCH)
    if find.dirty || .CHANGE in edit { source_find_refresh(find,a.source_view_lines) }
    count_rect:=ui.layout_next(ctx)
    options:=ui.Options{.ALIGN_CENTER}
    if len(find.matches)==0 { options+={.NO_INTERACT} }
    if .SUBMIT in ui.button(ctx,"",.ARROW_UP,options) { step=-1 }
    if .SUBMIT in ui.button(ctx,"",.ARROW_DOWN,options) { step=1 }
    if .SUBMIT in ui.button(ctx,"",.CLOSE) {
        find.open=false
        if ctx.focus_id==id { ui.set_focus(ctx,0) }
        return false
    }

    reveal:=false
    if .CHANGE in edit { reveal=source_find_move(find,1,anchor_line) }
    else if step!=0 { reveal=source_find_move(find,step,anchor_line) }
    if find.query.length>0 {
        count:=len(find.matches)
        label:=fmt.tprintf("%d matches",count)
        if find.current>0 { label=fmt.tprintf("%d / %d",find.current,count) }
        ui.draw_control_text(ctx,label,count_rect,.SECONDARY_TEXT,{.ALIGN_CENTER})
    }
    return reveal
}

source_find_column_x :: proc(ctx:^ui.Context,line:string,span:Source_Highlight_Span,column:int) -> i32 {
    if column<=span.start { return i32(span.x) }
    if column>=span.end { return i32(span.x+span.width) }
    return i32(span.x)+ctx.text_width(ui.Font(SOURCE_VIEW_FONT_TAG),line[span.start:column])
}

source_find_reveal :: proc(a:^Editor,cnt:^ui.Container,viewport:ui.Rect,gutter:i32) {
    find:=&a.source_find; ctx:=&a.ui
    match:=find.matches[find.current-1]
    if ctx.autoscroll.target==cnt { ctx.autoscroll={} }
    top:=i32(match.line)*SOURCE_VIEW_LINE_HEIGHT+ctx.style.padding
    if top<cnt.scroll.y || top+SOURCE_VIEW_LINE_HEIGHT>cnt.scroll.y+viewport.h {
        cnt.scroll.y=max(0,top-viewport.h/3)
    }
    line:=a.source_view_lines[match.line]
    left,right:=i32(0),i32(0)
    for span in a.source_view_highlights[match.line] {
        if span.start<=match.start && match.start<span.end { left=source_find_column_x(ctx,line,span,match.start) }
        if span.start<match.end && match.end<=span.end {
            right=source_find_column_x(ctx,line,span,match.end)
            break
        }
    }
    width:=max(1,viewport.w-gutter-2*ctx.style.padding)
    if left<cnt.scroll.x || right>cnt.scroll.x+width { cnt.scroll.x=max(0,left-width/4) }
}

source_find_draw_span :: proc(ctx:^ui.Context,find:^Source_Find,index:^int,line_index:int,line:string,span:Source_Highlight_Span,x,y:i32) {
    matches:=find.matches[:]
    for index^<len(matches) {
        match:=matches[index^]
        if match.line>line_index || match.line==line_index && match.end>span.start { break }
        index^+=1
    }
    for match,offset in matches[index^:] {
        if match.line!=line_index || match.start>=span.end { break }
        left:=source_find_column_x(ctx,line,span,max(match.start,span.start))
        right:=source_find_column_x(ctx,line,span,min(match.end,span.end))
        active:=index^+offset+1==find.current
        r:=ui.Rect{x+left,y,max(1,right-left),18}
        ui.draw_rect(ctx,r,SOURCE_FIND_CURRENT if active else SOURCE_FIND_MATCH)
        if active { ui.draw_rect(ctx,{r.x,r.y+r.h-1,r.w,1},ctx.style.colors[.ACCENT]) }
    }
}
