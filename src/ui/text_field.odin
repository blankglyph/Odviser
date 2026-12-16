package ui

import "core:strings"
import edit "core:text/edit"
import "core:unicode/utf8"

textbox :: proc(c:^Context,bytes:[]u8,length:^int) -> Result {
    return textbox_raw(c,bytes,length,get_id(c,uintptr(raw_data(bytes))),layout_next(c))
}

Text_Edit_Kind :: enum { None, Typing, Backspace, Delete, Atomic }

text_edit_group :: proc(c:^Context,kind:Text_Edit_Kind) {
    if kind!=c.text_edit_kind || kind==.Atomic { c.editor.last_edit_time={} }
    c.text_edit_kind=kind
}

text_shortcut :: proc(c:^Context,key:Key) -> bool {
    mods:=c.key_modifiers[key]
    return key in c.key_pressed_bits && mods.ctrl && !mods.alt
}

textbox_input :: proc(c:^Context) -> string {
    if text_shortcut(c,.V) {
        if !c.paste_loaded {
            if c.editor.get_clipboard!=nil { c.paste_text,_=c.editor.get_clipboard(c.editor.clipboard_user_data) }
            c.paste_loaded=true
        }
        return c.paste_text
    }
    if .CTRL in c.key_down_bits && .ALT not_in c.key_down_bits { return "" }
    return strings.to_string(c.text_input)
}

// Literal nodes can have arbitrarily long values. Include history snapshots
// when sizing their scratch buffer so undo can restore a large deletion.
textbox_capacity :: proc(c:^Context,id:Id,length:int) -> int {
    if c.focus_id!=id { return length }
    size:=length+len(textbox_input(c))
    if c.editor.id==u64(id) {
        for stack in ([2][]^edit.Undo_State{c.editor.undo[:],c.editor.redo[:]}) {
            if len(stack)>0 { size=max(size,stack[len(stack)-1].len) }
        }
    }
    return size
}

textbox_pointer :: proc(c:^Context,id:Id,r:Rect,value:string,lines:[]Text_Line=nil,pitch:i32=0) {
    if c.active!=id { return }
    state:=&c.editor
    position :: proc(c:^Context,r:Rect,value:string,lines:[]Text_Line,pitch:i32,p:Vec2,character:=false) -> int {
        if len(lines)==0 { return caret_at(c,value,p.x-r.x-c.text_offset,character) }
        line:=lines[clamp(int((p.y-r.y)/pitch),0,len(lines)-1)]
        offset:=line.start+caret_at(c,value[line.start:line.end],p.x-r.x,character)
        c.caret_at_wrap_end=offset==line.end && !character
        return offset
    }
    if .LEFT in c.mouse_pressed_bits {
        head:=position(c,r,value,lines,pitch,c.press_point)
        c.text_drag_words=c.left_clicks==2
        if c.text_drag_words {
            span:=text_word_span(value,position(c,r,value,lines,pitch,c.press_point,true))
            if .SHIFT in c.key_down_bits { state.selection[0]=span.start if head<state.selection[1] else span.end }
            else { state.selection={span.end,span.start} }
            c.text_drag_span={min(state.selection[0],state.selection[1]),max(state.selection[0],state.selection[1])}
        } else {
            state.selection[0]=head
            if .SHIFT not_in c.key_down_bits { state.selection[1]=head }
        }
        state.last_edit_time={}
        c.caret_blink_start=c.frame_time
    }
    pointer:=c.release_point if .LEFT in c.mouse_released_bits else c.mouse_pos
    if .LEFT not_in c.mouse_down_bits && .LEFT not_in c.mouse_released_bits { return }
    if pointer==c.press_point && .LEFT in c.mouse_pressed_bits { return }
    if c.text_drag_words {
        span:=text_word_span(value,position(c,r,value,lines,pitch,pointer,true))
        lo,hi:=c.text_drag_span[0],c.text_drag_span[1]
        if span.start<lo { state.selection={span.start,hi} }
        else if span.end>hi { state.selection={span.end,lo} }
        else { state.selection={hi,lo} }
    } else { state.selection[0]=position(c,r,value,lines,pitch,pointer) }
}

// Single-line settings and name fields present a pasted line break as a space.
// String literals opt into raw input because these characters carry meaning.
single_line_input :: proc(value:string) -> string {
    if !strings.contains_any(value,"\r\n\t\u0085\u2028\u2029") { return value }
    b:strings.Builder; strings.builder_init(&b,context.temp_allocator)
    for ch,index in value {
        switch ch {
        case '\n': if index==0 || value[index-1]!='\r' { strings.write_byte(&b,' ') }
        case '\r','\t','\u0085','\u2028','\u2029': strings.write_byte(&b,' ')
        case: strings.write_rune(&b,ch)
        }
    }
    return strings.to_string(b)
}

textbox_keys :: proc(c:^Context,capacity:int,raw_input:bool,multiline:=false) -> (result:Result) {
    state:=&c.editor
    if text_shortcut(c,.A) { state.selection={len(state.builder.buf),0}; state.last_edit_time={} }
    if text_shortcut(c,.C) && edit.has_selection(state) { _=edit.copy(state) }
    if text_shortcut(c,.X) && edit.has_selection(state) {
        text_edit_group(c,.Atomic)
        if edit.cut(state) { result+={.CHANGE} }
    }
    if text_shortcut(c,.Z) || text_shortcut(c,.Y) {
        redo:=text_shortcut(c,.Y) || c.key_modifiers[.Z].shift
        history,other:=&state.undo,&state.redo
        if redo { history,other=other,history }
        if len(history^)>0 && history^[len(history^)-1].len<=capacity {
            edit.undo(state,history,other)
            state.last_edit_time={}
            return {.CHANGE}
        }
    }
    inserted:=textbox_input(c)
    if !raw_input { inserted=single_line_input(inserted) }
    if multiline && strings.contains(inserted,"\r") {
        inserted,_=strings.replace_all(inserted,"\r\n","\n",context.temp_allocator)
        inserted,_=strings.replace_all(inserted,"\r","\n",context.temp_allocator)
    }
    if inserted!="" {
        room:=capacity-len(state.builder.buf)+abs(state.selection[0]-state.selection[1])
        n:=min(len(inserted),room)
        for n>0 && n<len(inserted) && inserted[n]&0xc0==0x80 { n-=1 }
        text_edit_group(c,.Atomic if text_shortcut(c,.V) else .Typing)
        if n>0 && edit.input_text(state,inserted[:n])>0 { result+={.CHANGE} }
        if text_shortcut(c,.V) { state.last_edit_time={} }
    }
    if multiline && .RETURN in c.key_pressed_bits {
        text_edit_group(c,.Atomic)
        if edit.input_text(state,"\n")>0 { result+={.CHANGE} }
    }
    for key in c.key_pressed_bits {
        #partial switch key {
        case .LEFT,.RIGHT,.BACKSPACE,.DELETE,.HOME,.END,.W:
        case: continue
        }
        word:=text_shortcut(c,key)
        if multiline && !word && (key==.HOME || key==.END) { continue }
        if key==.W && !word { continue }
        value:=strings.to_string(state.builder^)
        forward:=key==.RIGHT || key==.DELETE
        deleting:=key==.BACKSPACE || key==.DELETE || key==.W
        shift:=c.key_modifiers[key].shift
        target:=state.selection[0]
        if key==.HOME { target=0 }
        else if key==.END { target=len(value) }
        else if word { target=text_word_boundary(value,target,forward) }
        else { target=edit.translate_position(state,.Right if forward else .Left) }
        if deleting {
            if !edit.has_selection(state) && target==state.selection[0] { continue }
            kind:=Text_Edit_Kind.Delete if forward else Text_Edit_Kind.Backspace
            text_edit_group(c,.Atomic if word || edit.has_selection(state) else kind)
            if edit.has_selection(state) { edit.selection_delete(state) }
            else {
                head:=state.selection[0]
                edit.remove(state,min(head,target),max(head,target))
                state.selection={min(head,target),min(head,target)}
            }
            result+={.CHANGE}
        } else {
            if !shift && !word && edit.has_selection(state) {
                if key==.LEFT { target=min(state.selection[0],state.selection[1]) }
                if key==.RIGHT { target=max(state.selection[0],state.selection[1]) }
            }
            state.selection[0]=target
            if !shift { state.selection[1]=target }
            state.last_edit_time={}
            c.caret_blink_start=c.frame_time
        }
    }
    return
}

// The context keeps selection and undo history, but borrows bytes only during this call.
begin_text_edit :: proc(c:^Context,id:Id,bytes:[]u8,length:int) {
    buffer:=&c.text_edit_builder
    buffer^=strings.builder_from_bytes(bytes)
    non_zero_resize(&buffer.buf,length)
    state:=&c.editor
    if state.id!=u64(id) {
        edit.begin(state,u64(id),buffer)
        state.translate_by_grapheme=true
        state.last_edit_time={}
        c.caret_blink_start=c.frame_time
    }
    state.builder=buffer
    edit.update_time(state)
    for &pos in state.selection { pos=clamp(pos,0,length); for pos>0 && pos<length && bytes[pos]&0xc0==0x80 { pos-=1 } }
}

end_text_edit :: proc(c:^Context) {
    c.editor.builder=nil
    c.text_edit_builder={}
}

textbox_raw :: proc(c:^Context,bytes:[]u8,length:^int,id:Id,bounds:Rect,placeholder:="",raw_input:=false,leading_icon:Icon=.NONE) -> (result:Result) {
    r:=bounds
    if hot(c,r) { c.text_hovered=true }
    if .LEFT in c.mouse_pressed_bits {
        if pressed_over(c,r) { set_focus(c,id); c.active=id }
        else if c.focus_id==id { set_focus(c,0) }
    }
    register_focus(c,id,r)
    draw_control_frame(c,id,r,.BASE)
    if leading_icon!=.NONE {
        width:=min(r.h,r.w)
        draw_icon(c,leading_icon,{r.x,r.y,width,r.h},c.style.colors[.SECONDARY_TEXT])
        r.x+=width; r.w-=width
    }
    if c.focus_id!=id {
        if length^==0 { draw_control_text(c,placeholder,r,.SECONDARY_TEXT) }
        else { draw_control_text(c,string(bytes[:length^]),r,.TEXT) }
        return
    }
    begin_text_edit(c,id,bytes,length^)
    defer end_text_edit(c)
    state:=&c.editor
    before:=state.selection
    textbox_pointer(c,id,r,string(bytes[:length^]))
    result=textbox_keys(c,len(bytes),raw_input)
    if before!=state.selection || .CHANGE in result { c.caret_blink_start=c.frame_time }

    length^=len(c.text_edit_builder.buf)
    value:=string(bytes[:length^])
    font:=c.style.font
    head:=c.text_width(font,value[:state.selection[0]])
    tail:=c.text_width(font,value[:state.selection[1]])
    pad:=c.style.padding
    c.text_offset=min(pad,max(pad-head,min(c.text_offset,r.w-pad-head-1)))
    x:=r.x+c.text_offset
    h:=c.text_height(font)
    y:=r.y+(r.h-h)/2
    push_clip_rect(c,{r.x+1,r.y+1,max(0,r.w-2),max(0,r.h-2)}); defer pop_clip_rect(c)
    draw_rect(c,{x+min(head,tail),y,abs(head-tail),h},c.style.colors[.SELECTION_BG])
    draw_text(c,font,value,{x,y},c.style.colors[.TEXT])
    if !edit.has_selection(state) && int(max(0,c.frame_time-c.caret_blink_start)*2)%2==0 {
        draw_rect(c,{x+head,y,2,h},c.style.colors[.ACCENT])
    }
    if .RETURN in c.key_pressed_bits { set_focus(c,0); result+={.SUBMIT} }
    return
}

caret_at :: proc(c:^Context,s:string,x:i32,character:=false)->int {
    if x<=0 || len(s)==0 { return 0 }
    if x>=c.text_width(c.style.font,s) { return len(s) }
    // Measure shaped prefixes at grapheme boundaries. Binary search avoids
    // measuring every prefix of a long literal during a pointer drag.
    offsets:=make([dynamic]int,allocator=context.temp_allocator)
    it:=utf8.decode_grapheme_iterator_make(s)
    for _,g in utf8.decode_grapheme_iterate(&it) { append(&offsets,g.byte_index) }
    append(&offsets,len(s))
    lo,hi:=0,len(offsets)-1
    for hi-lo>1 {
        mid:=(lo+hi)/2
        if c.text_width(c.style.font,s[:offsets[mid]])<=x { lo=mid } else { hi=mid }
    }
    if character { return offsets[lo] }
    left,right:=c.text_width(c.style.font,s[:offsets[lo]]),c.text_width(c.style.font,s[:offsets[hi]])
    return offsets[lo] if x-left<right-x else offsets[hi]
}
