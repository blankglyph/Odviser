package ui

import "core:strings"
import "core:unicode/utf8"

// Visual rows retain byte offsets in the original value. A soft wrap never
// inserts a newline or divides a grapheme, including inside a long word.
Text_Line :: struct { start,end:int }

Text_Fit :: #type proc(font:Font,text:string,width:i32) -> int

text_lines :: proc(c:^Context,value:string,width:i32,font:Maybe(Font)=nil,first_width:i32= -1,fit:Text_Fit=nil) -> []Text_Line {
    face:=font.? or_else c.style.font
    lines:=make([dynamic]Text_Line,allocator=context.temp_allocator)
    boundaries:=make([dynamic]int,allocator=context.temp_allocator)
    start:=0
    for paragraph in strings.split(value,"\n",context.temp_allocator) {
        clear(&boundaries)
        it:=utf8.decode_grapheme_iterator_make(paragraph)
        for _,g in utf8.decode_grapheme_iterate(&it) { append(&boundaries,g.byte_index) }
        append(&boundaries,len(paragraph))
        first,last:=0,len(boundaries)-1
        for {
            // A styled run can start partway through a row of Markdown.
            partial:=len(lines)==0 && first_width>=0 && first_width<width
            available:=first_width if partial else width
            lo:=first
            if fit!=nil {
                // Bound the shaping work for very long lines, then round
                // the fitted byte count down to a whole grapheme.
                hi:=min(last,first+160)
                for hi>first {
                    prefix:=paragraph[boundaries[first]:boundaries[hi]]
                    n:=fit(face,prefix,available)
                    if n<0 { lo= -1; break }
                    if n<len(prefix) || hi==last {
                        for lo<hi && boundaries[lo+1]-boundaries[first]<=n { lo+=1 }
                        break
                    }
                    hi=min(last,first+2*(hi-first))
                }
            }
            if fit==nil || lo<0 {
                hi:=min(last,first+64)
                lo=first
                for hi<last && c.text_width(face,paragraph[boundaries[first]:boundaries[hi]])<=available {
                    lo=hi; hi=min(last,first+2*(hi-first))
                }
                if c.text_width(face,paragraph[boundaries[first]:boundaries[hi]])<=available { lo=hi }
                for hi-lo>1 {
                    mid:=(lo+hi)/2
                    if c.text_width(face,paragraph[boundaries[first]:boundaries[mid]])<=available { lo=mid }
                    else { hi=mid }
                }
            }
            if lo<last {
                if !partial { lo=max(lo,first+1) }
                cut:=first if partial else lo
                for i:=lo; i>first; i-=1 {
                    if paragraph[boundaries[i]-1]==' ' { cut=i; break }
                }
                lo=cut
            }
            append(&lines,Text_Line{start+boundaries[first],start+boundaries[lo]})
            if lo==last { break }
            first=lo
        }
        start+=len(paragraph)+1
    }
    return lines[:]
}

// A soft wrap shares a byte offset with the next row. End, vertical
// navigation and pointer placement can put the caret on the earlier row.
text_line_at :: proc(lines:[]Text_Line,offset:int,prefer_end:bool) -> int {
    for line,i in lines {
        if offset<line.start { return i-1 }
        if prefer_end && offset==line.end { return i }
    }
    return len(lines)-1
}

text_line_navigation :: proc(c:^Context,value:string,lines:[]Text_Line) {
    state:=&c.editor
    for key in c.key_pressed_bits {
        if text_shortcut(c,key) { continue }
        head:=state.selection[0]
        index:=text_line_at(lines,head,c.caret_at_wrap_end)
        line:=lines[index]
        #partial switch key {
        case .HOME: head=line.start; c.caret_at_wrap_end=false
        case .END: head=line.end; c.caret_at_wrap_end=true
        case .UP,.DOWN:
            target:=index+(1 if key==.DOWN else -1)
            if target<0 || target>=len(lines) { continue }
            x:=c.text_width(c.style.font,value[line.start:head])
            next:=lines[target]
            head=next.start+caret_at(c,value[next.start:next.end],x)
            c.caret_at_wrap_end=head==next.end
        case: continue
        }
        state.selection[0]=head
        if !c.key_modifiers[key].shift { state.selection[1]=head }
        state.last_edit_time={}
    }
}

// A scrollable paragraph editor. The returned text borrows frame memory on
// change, so the owner can store it directly with the rest of its document.
multiline_textbox :: proc(c:^Context,name:string,id:Id,value:string,placeholder:="") -> (text:string,result:Result) {
    text=value
    area:=layout_next(c)
    cnt:=get_container(c,name)
    font,pad:=c.style.font,c.style.padding
    pitch:=c.text_height(font)+c.style.spacing
    width:=max(1,area.w-2*pad-c.style.scrollbar_size-2)
    lines:=text_lines(c,text,width)
    cnt.content_size={0,i32(len(lines))*pitch}
    layout_set_next(c,area,false)
    begin_panel(c,name)
    defer { end_panel(c); cnt.content_size={0,i32(len(lines))*pitch} }
    r:=get_layout(c).body
    if hot(c,cnt.body) { c.text_hovered=true }
    if .LEFT in c.mouse_pressed_bits {
        if pressed_over(c,cnt.body) { set_focus(c,id); c.active=id }
        else if c.focus_id==id { set_focus(c,0) }
    }
    if c.focus_id==id && .ESCAPE in c.key_pressed_bits { set_focus(c,0) }
    register_focus(c,id,cnt.body)
    focused:=c.focus_id==id
    draw_control_frame(c,id,cnt.body,.BASE)
    head,tail,caret:=0,0,-1
    if focused {
        bytes:=make([]u8,textbox_capacity(c,id,len(value))+1,context.temp_allocator)
        copy(bytes,value)
        fresh:=c.editor.id!=u64(id)
        begin_text_edit(c,id,bytes,len(value))
        defer end_text_edit(c)
        state:=&c.editor
        if fresh { state.selection={len(value),len(value)} }
        before:=state.selection
        was_end:=c.caret_at_wrap_end
        textbox_pointer(c,id,r,value,lines,pitch)
        text_line_navigation(c,value,lines)
        after_navigation:=state.selection
        result=textbox_keys(c,len(bytes),true,multiline=true)
        if .CHANGE in result || state.selection!=after_navigation { c.caret_at_wrap_end=false }
        if .CHANGE in result {
            text=strings.to_string(c.text_edit_builder)
            lines=text_lines(c,text,width)
        }
        head,tail=state.selection[0],state.selection[1]
        caret=text_line_at(lines,head,c.caret_at_wrap_end)
        if fresh || state.selection!=before || was_end!=c.caret_at_wrap_end || .CHANGE in result {
            c.caret_blink_start=c.frame_time
            top:=i32(caret)*pitch
            cnt.scroll.y=clamp(cnt.scroll.y,max(0,top+pitch-r.h),max(top,top+pitch-r.h))
            r.y=cnt.body.y+pad-cnt.scroll.y
        }
    }
    if text=="" { draw_text(c,font,placeholder,{r.x+3,r.y},c.style.colors[.SECONDARY_TEXT]) }
    first:=max(0,int((cnt.scroll.y-pad)/pitch))
    last:=min(len(lines),first+int(cnt.body.h/pitch)+3)
    for i in first..<last {
        line:=lines[i]
        y:=r.y+i32(i)*pitch
        lo:=clamp(min(head,tail),line.start,line.end)
        hi:=clamp(max(head,tail),line.start,line.end)
        if lo<hi {
            x0:=c.text_width(font,text[line.start:lo])
            x1:=c.text_width(font,text[line.start:hi])
            draw_rect(c,{r.x+x0,y,x1-x0,pitch},c.style.colors[.SELECTION_BG])
        }
        draw_text(c,font,text[line.start:line.end],{r.x,y},c.style.colors[.TEXT])
        if i==caret && head==tail && int(max(0,c.frame_time-c.caret_blink_start)*2)%2==0 {
            x:=c.text_width(font,text[line.start:head])
            draw_rect(c,{r.x+x,y,2,c.text_height(font)},c.style.colors[.ACCENT])
        }
    }
    return
}
