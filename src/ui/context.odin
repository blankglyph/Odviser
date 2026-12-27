package ui

import "base:runtime"
import "core:mem"
import "core:strings"
import edit "core:text/edit"

Id :: distinct u64
Font :: distinct uintptr
Frame_Index :: int
Vec2 :: [2]i32
Rect :: struct { x, y, w, h: i32 }
Color :: struct { r, g, b, a: u8 }
Icon :: enum { NONE, CLOSE, CHECK, COLLAPSED, EXPANDED, PROCEDURE, OVERLOAD, IMPORT, TYPE, CONSTANT, GLOBAL, FOREIGN, RADIO_OFF, RADIO_ON, ARROW_LEFT, ARROW_RIGHT, ARROW_UP, ARROW_DOWN, SEARCH, BRAND, MEMORY, FILE, FOLDER, UNRESOLVED, PLUS, MARKDOWN }
Role :: enum { TEXT, TITLE_TEXT, WINDOW_BG, TITLE_BG, PANEL_BG, BORDER, BUTTON, BUTTON_HOVER, BUTTON_FOCUS, BASE, BASE_HOVER, BASE_FOCUS, SCROLL_BASE, SCROLL_THUMB, SCROLL_HOVER, SELECTION_BG, DISABLED_TEXT, DISABLED_BG, ACCENT, SPLITTER_BG, SPLITTER_LINE, SECONDARY_TEXT, CHROME, ON_ACCENT, ACCENT_HOVER }
Options :: bit_set[enum { ALIGN_CENTER, NO_FRAME, NO_TITLE, NO_CLOSE, NO_RESIZE, NO_SCROLL, NO_INTERACT, SELECTED, FLAT, PRIMARY }]
Result :: bit_set[enum { CHANGE, SUBMIT }]
Mouse :: enum { LEFT, RIGHT, MIDDLE }
Key :: enum { SHIFT, CTRL, ALT, BACKSPACE, DELETE, RETURN, LEFT, RIGHT, HOME, END, A, X, C, V, SPACE, ESCAPE, W, Z, Y, UP, DOWN }
Key_Modifiers :: struct { ctrl,shift,alt:bool }
Style :: struct {
    colors: [Role]Color,
    font, heading_font, emphasis_font: Font,
    size: Vec2,
    padding, spacing, title_height, scrollbar_size, thumb_size: i32,
}

Command_Rect :: struct { rect: Rect, color: Color, corner:i32 }
Command_Text :: struct { font: Font, str: string, pos: Vec2, color: Color }
Command_Icon :: struct { id: Icon, rect: Rect, color: Color }
Command_Wire :: struct { from, to: [2]f32, width: f32, color: Color, dashed:bool }
Command_Triangle :: struct { points: [3]Vec2, color: Color }
Command_Image :: struct { texture:rawptr, rect:Rect }
Command :: union { Command_Rect, Command_Text, Command_Icon, Command_Wire, Command_Triangle, Command_Image }
Draw_Item :: struct { variant: Command, clip: Rect }

Container :: struct {
    rect, body: Rect,
    scroll, content_size: Vec2,
    open: bool,
    last_frame: int,
    root: bool,
    layer: int,
    focus_group: ^Container, // optional shared Tab order for panels drawn separately
}
Layout :: struct {
    body: Rect,
    next_row, row_y, x, intrinsic_x, height: i32,
    widths: [16]i32,
    column, columns: int,
    extent: Vec2,
    override: Rect,
    has_override, relative: bool,
    container: ^Container,
}

Context :: struct {
    style: Style,
    text_width: proc(Font, string) -> i32,
    text_height: proc(Font) -> i32,
    frame: Frame_Index,
    focus_id, active: Id,
    focus_seen: bool,
    focus_order: [dynamic]Focus_Item,
    layer: int,
    hover_root, root, scroll_target: ^Container,
    scroll_regions: [dynamic]Scroll_Region,
    autoscroll: Autoscroll,
    scrollbar: Scrollbar_State,
    middle_press_point: Vec2,
    middle_captured: bool,
    frame_time: f64,
    press_root,release_root:^Container,
    press_point,release_point:Vec2,
    containers: map[Id]^Container,
    ids: [dynamic]Id,
    layouts: [dynamic]Layout,
    clips: [dynamic]Rect,
    commands: [dynamic]Draw_Item,
    frame_strings: mem.Dynamic_Arena,
    text_input: strings.Builder,
    editor: edit.State,
    text_edit_builder: strings.Builder,
    text_offset: i32,
    text_edit_kind: Text_Edit_Kind,
    text_hovered, text_drag_words: bool,
    caret_at_wrap_end: bool,
    text_drag_span: [2]int,
    caret_blink_start: f64,
    left_clicks: u8,
    paste_text: string,
    paste_loaded: bool,
    key_modifiers: [Key]Key_Modifiers,
    mouse_pos, last_mouse, mouse_delta, wheel: Vec2,
    mouse_pressed_bits, mouse_released_bits, mouse_down_bits: bit_set[Mouse],
    key_pressed_bits, key_down_bits: bit_set[Key],
}
Focus_Item :: struct { id: Id, root: ^Container }

init :: proc(c: ^Context, set_clipboard: proc(rawptr,string)->bool, get_clipboard: proc(rawptr)->(string,bool)) {
    context.allocator = runtime.default_context().allocator
    c.style = {padding=5, spacing=4, title_height=24, scrollbar_size=12, thumb_size=32}
    configure_style(c)
    c.containers = make(map[Id]^Container)
    c.ids = make([dynamic]Id)
    c.layouts = make([dynamic]Layout)
    c.clips = make([dynamic]Rect)
    c.commands = make([dynamic]Draw_Item)
    c.focus_order = make([dynamic]Focus_Item)
    c.scroll_regions = make([dynamic]Scroll_Region)
    mem.dynamic_arena_init(&c.frame_strings)
    strings.builder_init(&c.text_input)
    edit.init(&c.editor, context.allocator, context.allocator)
    c.editor.set_clipboard, c.editor.get_clipboard = set_clipboard, get_clipboard
}

// Between frames the previous project's containers, editor undo buffer,
// focus and input captures can all be discarded. Keep the window bindings.
reset_workspace :: proc(c:^Context) {
    if c.commands.allocator.procedure==nil { return } // Headless editor.
    style,width,height:=c.style,c.text_width,c.text_height
    set_clipboard,get_clipboard:=c.editor.set_clipboard,c.editor.get_clipboard
    frame,now,mouse:=c.frame,c.frame_time,c.mouse_pos
    destroy(c)
    c^={}
    init(c,set_clipboard,get_clipboard)
    c.style=style; c.text_width=width; c.text_height=height
    c.frame=frame; c.frame_time=now; c.mouse_pos=mouse; c.last_mouse=mouse
}

destroy :: proc(c: ^Context) {
    for _, container in c.containers { free(container, runtime.default_context().allocator) }
    delete(c.containers)
    delete(c.ids)
    delete(c.clips)
    delete(c.layouts)
    delete(c.commands)
    delete(c.focus_order)
    delete(c.scroll_regions)
    strings.builder_destroy(&c.text_input)
    edit.destroy(&c.editor)
    mem.dynamic_arena_destroy(&c.frame_strings)
}

get_id :: proc(c: ^Context, value: $T) -> Id {
    hash := u64(14695981039346656037)
    if len(c.ids)>0 { hash = u64(c.ids[len(c.ids)-1]) }
    when T == string {
        for b in transmute([]u8)value { hash = (hash ~ u64(b))*1099511628211 }
    } else {
        hash = (hash ~ u64(value))*1099511628211
    }
    return Id(hash)
}
push_id :: proc(c: ^Context, value: $T) { append(&c.ids, get_id(c,value)) }
pop_id :: proc(c: ^Context) { pop(&c.ids) }

contains :: proc(r: Rect, p: Vec2) -> bool {
    return p.x>=r.x && p.y>=r.y && p.x<r.x+r.w && p.y<r.y+r.h
}
intersection :: proc(a,b: Rect) -> Rect {
    x,y := max(a.x,b.x),max(a.y,b.y)
    return {x,y,max(0,min(a.x+a.w,b.x+b.w)-x),max(0,min(a.y+a.h,b.y+b.h)-y)}
}
clip :: proc(c: ^Context) -> Rect { return c.clips[len(c.clips)-1] }
push_clip_rect :: proc(c: ^Context, r: Rect) {
    area:=r
    if len(c.clips)>0 { area=intersection(r,clip(c)) }
    append(&c.clips,area)
}
pop_clip_rect :: proc(c: ^Context) { pop(&c.clips) }

begin :: proc(c: ^Context,modal:^Container=nil,tab:=false,now:f64=0,allow_autoscroll:=true) {
    c.frame+=1
    c.frame_time=now
    c.text_hovered=false
    c.paste_loaded=false; c.paste_text=""
    clear(&c.commands)
    mem.dynamic_arena_free_all(&c.frame_strings)
    c.mouse_delta=c.mouse_pos-c.last_mouse
    c.last_mouse=c.mouse_pos
    c.scrollbar.hovered=false
    c.scrollbar.dragging=false
    if c.scrollbar.id!=0 && modal!=nil && c.scrollbar.root!=modal {
        if c.active==c.scrollbar.id { c.active=0 }
        c.scrollbar={}
    }
    c.hover_root=root_at(c,c.mouse_pos,c.frame-1)
    begin_autoscroll(c,modal,allow_autoscroll)
    if .LEFT in c.mouse_pressed_bits { c.press_root=root_at(c,c.press_point,c.frame-1) }
    if .LEFT in c.mouse_released_bits { c.release_root=root_at(c,c.release_point,c.frame-1) }
    if modal!=nil {
        capture_root(c,modal)
        for item in c.focus_order {
            if item.id==c.focus_id && item.root!=modal { set_focus(c,0); break }
        }
    }
    if tab { navigate_focus(c,.SHIFT in c.key_down_bits) }
    clear(&c.focus_order)
    c.layer=0
    c.focus_seen=false
    c.scroll_target=nil
}
root_at :: proc(c:^Context,p:Vec2,frame:Frame_Index)->^Container {
    best:^Container
    for _,w in c.containers {
        if w.root && w.open && w.last_frame==frame && contains(w.rect,p) &&
            (best==nil || w.layer>best.layer) { best=w }
    }
    return best
}
capture_root :: proc(c:^Context,w:^Container) {
    c.hover_root,c.press_root,c.release_root=w,w,w
}

// Traverse controls in visual order within the active panel or dialog.
// The canvas reserves Tab for graph navigation when no widget owns focus.
navigate_focus :: proc(c:^Context,backwards:bool) {
    items:=c.focus_order[:]
    root:=c.hover_root
    previous:=-1
    for item,i in items {
        if item.id==c.focus_id { previous=i; root=item.root; break }
    }
    if root==nil { return }
    if root.focus_group!=nil { root=root.focus_group }
    if previous<0 && backwards { previous=0 }
    for offset in 1..=len(items) {
        step:=-offset if backwards else offset
        index:=(previous+step+len(items))%len(items)
        panel:=items[index].root
        if panel==root || panel!=nil && panel.focus_group==root { set_focus(c,items[index].id); return }
    }
}
register_focus :: proc(c:^Context,id:Id,r:Rect) {
    area:=intersection(r,clip(c))
    if area.w<=0 || area.h<=0 { return }
    append(&c.focus_order,Focus_Item{id,c.root})
    if c.focus_id==id { c.focus_seen=true }
}
end :: proc(c: ^Context) {
    if c.autoscroll.seen!=c.frame { c.autoscroll={} }
    if c.scroll_target!=nil && c.scrollbar.id==0 { c.scroll_target.scroll+=c.wheel }
    if c.scrollbar.id!=0 && !c.scrollbar.dragging {
        if c.active==c.scrollbar.id { c.active=0 }
        c.scrollbar.id=0
        c.scrollbar.root=nil
    }
    if !c.focus_seen { set_focus(c,0) }
    if .LEFT not_in c.mouse_down_bits { c.active=0 }
    c.mouse_pressed_bits={}
    c.mouse_released_bits={}
    c.key_pressed_bits={}
    c.wheel={}
    strings.builder_reset(&c.text_input)
}
set_focus :: proc(c: ^Context, id: Id) {
    if c.focus_id!=id {
        c.text_offset=c.style.padding
        c.caret_blink_start=c.frame_time
        c.text_drag_words=false
        c.caret_at_wrap_end=false
        if c.editor.id!=0 { edit.end(&c.editor) }
    }
    c.focus_id=id
}
input_mouse_move :: proc(c: ^Context,x,y:i32) { c.mouse_pos={x,y} }
input_mouse_down :: proc(c: ^Context,x,y:i32,b:Mouse,clicks:u8=1) {
    if b==.LEFT { c.press_point={x,y}; c.left_clicks=clicks }
    if b==.MIDDLE { c.middle_press_point={x,y} }
    c.mouse_down_bits+={b}; c.mouse_pressed_bits+={b}
}
input_mouse_up :: proc(c: ^Context,x,y:i32,b:Mouse) {
    if b==.LEFT { c.release_point={x,y} }
    c.mouse_down_bits-={b}; c.mouse_released_bits+={b}
}
input_scroll :: proc(c: ^Context,x,y:i32) { c.wheel+=Vec2{x,y} }
input_key_down :: proc(c: ^Context,k:Key) {
    c.key_pressed_bits+={k}; c.key_down_bits+={k}
    c.key_modifiers[k]={.CTRL in c.key_down_bits,.SHIFT in c.key_down_bits,.ALT in c.key_down_bits}
}
input_key_up :: proc(c: ^Context,k:Key) { c.key_down_bits-={k} }
input_text :: proc(c: ^Context,s:string) { strings.write_string(&c.text_input,s) }

configure_style :: proc(ctx:^Context) {
    ctx.style.colors={
        .TEXT={224,232,234,255},          .TITLE_TEXT={241,247,246,255},
        .SECONDARY_TEXT={164,183,189,255}, .DISABLED_TEXT={131,147,155,255},
        .CHROME={17,25,30,255},           .WINDOW_BG={29,37,44,255},
        .PANEL_BG={23,31,37,255},         .TITLE_BG={40,55,61,255},
        .BASE={17,24,30,255},             .BASE_HOVER={27,40,46,255},
        .BASE_FOCUS={29,45,49,255},       .BORDER={65,80,88,255},
        .BUTTON={44,56,64,255},           .BUTTON_HOVER={54,72,80,255},
        .BUTTON_FOCUS={44,76,76,255},     .DISABLED_BG={35,44,50,255},
        .SELECTION_BG={43,77,80,255},     .ACCENT={128,222,192,255},
        .ON_ACCENT={14,39,34,255},        .ACCENT_HOVER={164,237,212,255},
        .SCROLL_BASE={20,28,34,255},      .SCROLL_THUMB={89,110,121,255},
        .SCROLL_HOVER={176,200,203,255},  .SPLITTER_BG={17,24,30,255},
        .SPLITTER_LINE={83,105,114,255},
    }
    ctx.style.title_height=32
    ctx.style.size={70,24}
}
