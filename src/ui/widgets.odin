package ui

import "core:fmt"
import "core:mem"
import "core:strings"

draw_rect :: proc(c:^Context, r:Rect, color:Color) {
    area:=intersection(clip(c),r)
    if area.w>0 && area.h>0 { append(&c.commands,Draw_Item{Command_Rect{area,color,0},clip(c)}) }
}
// Preserve the original corners when only part of a control is visible.
draw_surface :: proc(c:^Context,r:Rect,color:Color,corner:i32=3) {
    if area:=intersection(clip(c),r); area.w>0 && area.h>0 {
        append(&c.commands,Draw_Item{Command_Rect{r,color,corner},clip(c)})
    }
}
draw_box :: proc(c:^Context,r:Rect,color:Color) {
    draw_rect(c,{r.x,r.y,r.w,1},color)
    draw_rect(c,{r.x,r.y+r.h-1,r.w,1},color)
    draw_rect(c,{r.x,r.y+1,1,r.h-2},color)
    draw_rect(c,{r.x+r.w-1,r.y+1,1,r.h-2},color)
}
draw_icon :: proc(c:^Context,id:Icon,r:Rect,color:Color) {
    if area:=intersection(r,clip(c)); area.w>0 && area.h>0 {
        append(&c.commands,Draw_Item{Command_Icon{id,r,color},clip(c)})
    }
}
// The horizontal Bézier and its antialiased stroke fit inside the padded endpoint bounds.
draw_wire :: proc(c:^Context,from,to:[2]f32,width:f32,color:Color,dashed:=false) {
    bounds:=clip(c); pad:=width/2+1
    if bounds.w<=0 || bounds.h<=0 { return }
    if max(from.x,to.x)+pad<f32(bounds.x) || min(from.x,to.x)-pad>f32(bounds.x+bounds.w) ||
       max(from.y,to.y)+pad<f32(bounds.y) || min(from.y,to.y)-pad>f32(bounds.y+bounds.h) { return }
    append(&c.commands,Draw_Item{Command_Wire{from,to,width,color,dashed},bounds})
}
draw_text :: proc(c:^Context,font:Font,s:string,p:Vec2,color:Color) {
    bounds:=clip(c)
    if s=="" || bounds.w<=0 || bounds.h<=0 || p.x>=bounds.x+bounds.w || p.y>=bounds.y+bounds.h || p.y+c.text_height(font)<=bounds.y { return }
    // Callers may pass a stack buffer. Keep command text through presentation and replay.
    owned:=strings.clone(s,mem.dynamic_arena_allocator(&c.frame_strings))
    append(&c.commands,Draw_Item{Command_Text{font,owned,p,color},bounds})
}
draw_control_frame :: proc(c:^Context,id:Id,r:Rect,role:Role,opt:Options={}) {
    color:=role
    if .NO_INTERACT not_in opt {
        if id==c.focus_id || id==c.active { color=.BUTTON_FOCUS if role==.BUTTON else .BASE_FOCUS }
        else if hot(c,r) { color=.BUTTON_HOVER if role==.BUTTON else .BASE_HOVER }
    }
    if .SELECTED in opt && color==.BUTTON { color=.BUTTON_FOCUS }
    if .NO_INTERACT in opt { color=.DISABLED_BG }
    focused:=id!=0 && id==c.focus_id && .NO_INTERACT not_in opt
    if .PRIMARY in opt && .NO_INTERACT not_in opt {
        draw_surface(c,r,c.style.colors[.ACCENT_HOVER if hot(c,r) || focused else .ACCENT])
        if focused { draw_box(c,r,c.style.colors[.TITLE_TEXT]) }
        return
    }
    if .FLAT in opt && !focused {
        if hot(c,r) || .SELECTED in opt { draw_surface(c,r,c.style.colors[color]) }
        return
    }
    draw_surface(c,r,c.style.colors[.ACCENT if focused else .BORDER])
    draw_surface(c,{r.x+1,r.y+1,r.w-2,r.h-2},c.style.colors[color],2)
}
draw_control_text :: proc(c:^Context,s:string,r:Rect,role:Role,opt:Options={},color:Maybe(Color)=nil) {
    if s=="" { return }
    push_clip_rect(c,r); defer pop_clip_rect(c)
    if clip(c).w<=0 || clip(c).h<=0 { return }
    x:=r.x+c.style.padding
    if .ALIGN_CENTER in opt { x=r.x+(r.w-c.text_width(c.style.font,s))/2 }
    draw_text(c,c.style.font,s,{x,r.y+(r.h-c.text_height(c.style.font))/2},color.? or_else c.style.colors[role])
}
heading :: proc(c:^Context,s:string) {
    previous:=c.style.font; c.style.font=c.style.heading_font
    draw_control_text(c,s,layout_next(c),.TITLE_TEXT)
    c.style.font=previous
}
caption :: proc(c:^Context,s:string) { draw_control_text(c,s,layout_next(c),.SECONDARY_TEXT) }
label :: proc(c:^Context,s:string) { draw_control_text(c,s,layout_next(c),.TEXT) }

DISPLAY_TAB_SPACES :: "    "

expand_display_tabs :: proc(s:string,allocator:=context.temp_allocator) -> string {
    expanded,_:=strings.replace_all(s,"\t",DISPLAY_TAB_SPACES,allocator)
    return expanded
}

text :: proc(c:^Context,s:string) {
    r:=layout_next(c)
    font:=c.style.font
    y:=r.y
    remaining:=expand_display_tabs(s)
    for paragraph in strings.split_lines_iterator(&remaining) {
        line:=paragraph
        if line=="" { y+=c.text_height(font)+c.style.spacing }
        for len(line)>0 {
            last_space,cut:=0,len(line)
            for ch,i in line {
                if ch==' ' {
                    if last_space>0 && c.text_width(font,line[:i])>r.w { cut=last_space; break }
                    last_space=i+1
                }
            }
            if cut==len(line) && last_space>0 && c.text_width(font,line)>r.w { cut=last_space }
            draw_text(c,font,line[:cut],{r.x,y},c.style.colors[.TEXT])
            y+=c.text_height(font)+c.style.spacing
            line=line[cut:]
        }
    }
    l:=get_layout(c)
    l.next_row=max(l.next_row,y-l.body.y)
    l.extent.y=max(l.extent.y,l.next_row-c.style.spacing)
}
button_pressed :: proc(c:^Context,id:Id,r:Rect) -> bool {
    pressed:=pressed_over(c,r)
    if pressed { c.active=id; set_focus(c,0) }
    register_focus(c,id,r)
    return pressed || (c.focus_id==id && .RETURN in c.key_pressed_bits)
}
button :: proc(c:^Context,s:string,icon:Icon=.NONE,opt:Options={.ALIGN_CENTER}) -> Result {
    r:=layout_next(c)
    id:=get_id(c,s) if s!="" else get_id(c,uintptr(icon))
    pressed:=.NO_INTERACT not_in opt && button_pressed(c,id,r)
    draw_control_frame(c,id,r,.BUTTON,opt)
    role:=Role.DISABLED_TEXT if .NO_INTERACT in opt else Role.ON_ACCENT if .PRIMARY in opt else Role.TEXT
    draw_control_text(c,s,r,role,opt)
    if icon!=.NONE { draw_icon(c,icon,r,c.style.colors[role]) }
    return {.SUBMIT} if pressed else {}
}

draw_tab_surface :: proc(c:^Context,r:Rect,border,fill:Color,selected:bool,corner:i32=4) {
    if r.w<=2 || r.h<=2 { return }
    draw_surface(c,r,border,corner)
    // Flat bases meet the strip's rule. The selected fill extends through it.
    base:=r.y+r.h-corner
    draw_rect(c,{r.x,base,r.w,corner},border)
    draw_surface(c,{r.x+1,r.y+1,r.w-2,r.h-2},fill,corner-1)
    draw_rect(c,{r.x+1,base,r.w-2,corner if selected else corner-1},fill)
    if selected { draw_rect(c,{r.x+corner,r.y+1,r.w-2*corner,2},c.style.colors[.ACCENT]) }
}

tab_button :: proc(c:^Context,label:string,selected:bool) -> bool {
    r:=layout_next(c)
    id:=get_id(c,label)
    pressed:=button_pressed(c,id,r)
    if selected || hot(c,r) {
        fill:=Role.BASE_FOCUS if selected else Role.BASE_HOVER
        draw_rect(c,r,c.style.colors[fill])
    }
    draw_control_text(c,label,r,.TEXT if selected else .SECONDARY_TEXT,{.ALIGN_CENTER})
    if selected { draw_rect(c,{r.x,r.y+r.h-2,r.w,2},c.style.colors[.ACCENT]) }
    if c.focus_id==id { draw_box(c,r,c.style.colors[.ACCENT]) }
    return pressed
}

SEGMENT_LABEL_INSET :: i32(24)

// One tab stop for the group, with Left and Right selecting adjacent segments.
segmented_choice :: proc(c:^Context,id:Id,r:Rect,labels:[]string,widths:[]i32,selected:int) -> int {
    if len(labels)==0 { return selected }
    choice:=selected
    x:=r.x
    for width,i in widths {
        if pressed_over(c,{x,r.y,width,r.h}) { choice=i; set_focus(c,id) }
        x+=width
    }
    register_focus(c,id,r)
    focused:=c.focus_id==id
    if focused {
        step:=int(.RIGHT in c.key_pressed_bits)-int(.LEFT in c.key_pressed_bits)
        if step!=0 { choice=(choice+step+len(labels))%len(labels) }
    }

    colors:=&c.style.colors
    highlight,shadow:=colors[.TITLE_TEXT],colors[.ON_ACCENT]
    highlight.a=64; shadow.a=88
    regular:=c.style.font
    draw_rect(c,r,colors[.PANEL_BG])
    x=r.x
    for width,i in widths {
        part:=Rect{x,r.y,width,r.h}
        hovered:=hot(c,part)
        if i==choice {
            face:=Rect{part.x+1,part.y+1,part.w-2,part.h-2}
            draw_rect(c,face,colors[.ACCENT_HOVER if focused else .ACCENT])
            draw_rect(c,{face.x,face.y,face.w,1},highlight)
            draw_rect(c,{face.x,face.y+1,1,face.h-3},highlight)
            draw_rect(c,{face.x,face.y+face.h-2,face.w,2},shadow)
            draw_rect(c,{face.x+face.w-1,face.y+1,1,face.h-3},shadow)
            c.style.font=c.style.emphasis_font
        } else if hovered {
            draw_rect(c,part,colors[.BUTTON_HOVER])
        }
        if i>0 { draw_rect(c,{x,r.y,1,r.h},colors[.BORDER]) }
        // Center the visible glyphs within the segment's taller font line box.
        label_area:=Rect{part.x,part.y,part.w,part.h-4}
        draw_control_text(c,labels[i],label_area,.ON_ACCENT if i==choice else .TEXT if hovered else .SECONDARY_TEXT,{.ALIGN_CENTER})
        c.style.font=regular
        x+=width
    }
    draw_box(c,r,colors[.SPLITTER_LINE])
    return choice
}

list_row_background :: proc(c:^Context,r:Rect,selected,focused:bool,divider:=false) {
    if selected { draw_rect(c,r,c.style.colors[.SELECTION_BG]) }
    else if hot(c,r) { draw_rect(c,r,c.style.colors[.BUTTON_HOVER]) }
    if divider { draw_rect(c,{r.x,r.y+r.h-1,r.w,1},c.style.colors[.BORDER]) }
    if focused || selected { draw_rect(c,{r.x,r.y,2,r.h},c.style.colors[.ACCENT]) }
}

disclosure :: proc(c:^Context,label:string,expanded:^bool) -> bool {
    r:=layout_next(c)
    id:=get_id(c,label)
    pressed:=button_pressed(c,id,r)
    focused:=c.focus_id==id && c.focus_seen
    if pressed || focused && .SPACE in c.key_pressed_bits { expanded^ = !expanded^ }
    if focused {
        if .LEFT in c.key_pressed_bits { expanded^=false }
        if .RIGHT in c.key_pressed_bits { expanded^=true }
    }
    list_row_background(c,r,false,focused)
    width:=min(r.h,r.w)
    draw_icon(c,.EXPANDED if expanded^ else .COLLAPSED,{r.x,r.y,width,r.h},c.style.colors[.SECONDARY_TEXT])
    draw_control_text(c,label,{r.x+width,r.y,r.w-width,r.h},.TEXT)
    return expanded^
}

integer_stepper :: proc(c:^Context,label:string,value,minimum,maximum:int) -> int {
    r:=layout_next(c)
    push_id(c,label); defer pop_id(c)
    width:=min(r.h+4,r.w/3)
    current:=clamp(value,minimum,maximum)
    next:=current
    for arrow in ([2]Icon{.ARROW_LEFT,.ARROW_RIGHT}) {
        decrease:=arrow==.ARROW_LEFT
        x:=r.x if decrease else r.x+r.w-width
        layout_set_next(c,{x,r.y,width,r.h},false)
        opt:Options
        if decrease && current==minimum || !decrease && current==maximum { opt={.NO_INTERACT} }
        if .SUBMIT in button(c,"",arrow,opt) {
            next=current-1 if decrease else current+1
        }
    }
    draw_control_text(c,fmt.tprintf("%s %d",label,next),{r.x+width,r.y,r.w-2*width,r.h},.TEXT,{.ALIGN_CENTER})
    return next
}
checkbox :: proc(c:^Context,s:string,state:^bool,enabled:=true,mixed:=false,label_color:Maybe(Color)=nil) -> Result {
    r:=layout_next(c)
    id:=get_id(c,s)
    if enabled { register_focus(c,id,r) }
    if enabled && pressed_over(c,r) { c.active=id; set_focus(c,0) }
    changed:=enabled && ((c.active==id && released_over(c,r)) || (c.focus_id==id && (.RETURN in c.key_pressed_bits || .SPACE in c.key_pressed_bits)))
    if changed { state^ = !state^ }
    checkbox_face(c,r,s,state^,id,enabled,mixed && !changed,label_color)
    return {.CHANGE} if changed else {}
}

checkbox_face :: proc(c:^Context,r:Rect,label:string,checked:bool,id:Id,enabled:bool,mixed:=false,label_color:Maybe(Color)=nil) {
    size:=min(16,r.h-2)
    box:=Rect{r.x+(r.h-size)/2,r.y+(r.h-size)/2,size,size}
    role:=Role.TEXT if enabled else Role.DISABLED_TEXT
    mark:=role
    if enabled && (checked || mixed) {
        fill:=Role.BUTTON_HOVER if hot(c,r) else Role.SELECTION_BG
        draw_surface(c,box,c.style.colors[fill],2)
        mark=.ACCENT
        if c.focus_id==id { draw_box(c,r,c.style.colors[.ACCENT]) }
    } else if enabled { draw_control_frame(c,id,box,.BASE) }
    else { draw_rect(c,box,c.style.colors[.BASE]); draw_box(c,box,c.style.colors[.BORDER]) }
    if mixed { draw_rect(c,{box.x+box.w/4,box.y+box.h/2-1,box.w/2,2},c.style.colors[mark]) }
    else if checked { draw_icon(c,.CHECK,box,c.style.colors[mark]) }
    draw_control_text(c,label,{r.x+r.h,r.y,r.w-r.h,r.h},role,color=label_color if enabled else nil)
}

Radio_Option :: struct($T:typeid) { value:T, label:string, disabled:bool }

radio_group :: proc(c:^Context,name:string,options:[$N]Radio_Option($T),selected:T) -> (choice:T,activated:bool) {
    group_id:=get_id(c,name)
    indicator :: 16
    pad:=c.style.padding
    widths:[N]i32
    selected_index:=0
    for option,i in options {
        widths[i]=3*pad+indicator+c.text_width(c.style.font,option.label)
        if option.value==selected { selected_index=i }
    }
    layout_row(c,widths[:],c.style.size.y)
    rects:[N]Rect
    choice=selected
    for option,i in options {
        rects[i]=layout_next(c)
        if !option.disabled && pressed_over(c,rects[i]) {
            set_focus(c,0)
            choice,activated=option.value,true
        }
    }
    register_focus(c,group_id,rects[selected_index])
    if c.focus_id==group_id && c.focus_seen {
        direction:=0
        if .LEFT in c.key_pressed_bits { direction = -1 }
        if .RIGHT in c.key_pressed_bits { direction=1 }
        if direction!=0 {
            for step in 1..=N {
                next:=(selected_index+step*direction+N)%N
                if !options[next].disabled {
                    choice,activated=options[next].value,true
                    break
                }
            }
        } else if !options[selected_index].disabled {
            activated=.SPACE in c.key_pressed_bits || .RETURN in c.key_pressed_bits
        }
    }
    for option,i in options {
        r:=rects[i]
        checked:=option.value==choice
        if !option.disabled && (checked || hot(c,r)) {
            draw_surface(c,r,c.style.colors[.SELECTION_BG if checked else .BASE_HOVER])
        }
        if checked && c.focus_id==group_id { draw_box(c,r,c.style.colors[.ACCENT]) }
        role:=Role.DISABLED_TEXT if option.disabled else Role.TEXT
        tint:=c.style.colors[.ACCENT] if checked && !option.disabled else c.style.colors[role]
        draw_icon(c,.RADIO_ON if checked else .RADIO_OFF,{r.x+pad,r.y+(r.h-indicator)/2,indicator,indicator},tint)
        draw_control_text(c,option.label,{r.x+pad+indicator,r.y,r.w-pad-indicator,r.h},role)
    }
    return
}

action_button :: proc(c:^Context,label:string,enabled:bool,selected:=false) -> bool {
    opts:=Options{.ALIGN_CENTER}
    if !enabled { opts+={.NO_INTERACT} }
    if selected { opts+={.SELECTED} }
    return .SUBMIT in button(c,label,.NONE,opts)
}

read_only_field :: proc(c:^Context,r:Rect,value:string) {
    draw_rect(c,r,c.style.colors[.BASE])
    draw_box(c,r,c.style.colors[.BORDER])
    draw_control_text(c,value,r,.TEXT)
}
