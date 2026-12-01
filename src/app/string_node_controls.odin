package main

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

string_value_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> gfx.Rectangle {
    r:=node_rect(a,g,n)
    return {r.x+8*g.zoom,r.y+38*g.zoom,r.width-16*g.zoom,24*g.zoom}
}

string_source_preview :: proc(a:^Editor,n:^e.Node) -> string {
    if a.catalog!=nil && n.source.file!="" {
        for entry in a.catalog.entries {
            if entry.file==nil || entry.file.fullpath!=n.source.file { continue }
            start,end:=clamp(n.source.offset,0,len(entry.file.src)),clamp(n.source.end_offset,0,len(entry.file.src))
            if end>start { return entry.file.src[start:end] }
        }
    }
    return fmt.tprintf("%q",n.value)
}

// Keep a source value on one line without changing the value that its socket carries.
string_value_preview :: proc(value:string) -> string {
    if value=="" { return "\"\"" }
    builder:strings.Builder; strings.builder_init(&builder,context.temp_allocator)
    for char,index in value {
        if char==utf8.RUNE_ERROR {
            _,width:=utf8.decode_rune_in_string(value[index:])
            if width==1 { strings.write_string(&builder,fmt.tprintf("\\x%02x",value[index])); continue }
        }
        switch char {
        case '\n': strings.write_string(&builder,"\\n")
        case '\r': strings.write_string(&builder,"\\r")
        case '\t': strings.write_string(&builder,"\\t")
        case 0: strings.write_string(&builder,"\\0")
        case:
            if char<32 || char==127 { strings.write_string(&builder,fmt.tprintf("\\x%02x",u32(char))) }
            else { strings.write_rune(&builder,char) }
        }
    }
    return strings.to_string(builder)
}

string_value_editor :: proc(a:^Editor,g:^e.Graph,n:^e.Node,id:ui.Id,r:ui.Rect) {
    ctx:=&a.ui
    // Strings imported from source can exceed the general inspector's fixed buffer.
    // Allocate enough room for the complete existing value and this frame's input.
    value:=e.literal_node_edit_text(n)
    buffer:=make([]u8,max(2048,ui.textbox_capacity(ctx,id,len(value)),len(value)+strings.builder_len(ctx.text_input)+2048),context.temp_allocator)
    copy(buffer,transmute([]u8)value); length:=len(value)
    result:=ui.textbox_raw(ctx,buffer,&length,id,r,raw_input=true)
    edit:=&a.node_string_edit
    same:=edit.graph==g.id && edit.node==n.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id}; same=true }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        a.memory_view.valid=false
        canvas_cache_invalidate(a)
        error:=e.record_literal_text(g,n.id,string(buffer[:length]))
        a.dirty=true; a.inspect_id=0
        if error=="" { a.status="Literal updated" } else { a.status=error }
    }
    if ctx.focus_id!=id {
        // The editor always receives raw text. A single-line preview can make
        // newlines and embedded NULs visible without rewriting or truncating it.
        ui.draw_control_frame(ctx,id,r,.BASE)
        ui.draw_control_text(ctx,string_value_preview(value),r,.TEXT)
    }
}

string_value_ui :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    if g.read_only || !e.text_literal_node(n) { return }
    r:=string_value_rect(a,g,n); mouse:=gfx.mouse_position()
    if gfx.contains(mouse,r) && gfx.contains(mouse,a.canvas) { a.node_control_hover=true }
    string_value_editor(a,g,n,ui.get_id(&a.ui,"string value"),{i32(r.x),i32(r.y),i32(r.width),i32(r.height)})
}

string_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui
    if e.string_node(n) {
        source_mode:=n.literal_source_mode; row(ctx,24)
        if .CHANGE in ui.checkbox(ctx,"Odin literal spelling",&source_mode) {
            checkpoint(a); a.status=e.record_string_literal_mode(g,n.id,source_mode); a.dirty=true; a.node_string_edit={}
        }
    }
    row(ctx,18); label:="String value"; if n.literal_source_mode { label="Quoted or raw Odin literal" }; if e.character_node(n) { label="Character literal" }; ui.label(ctx,label)
    row(ctx,26); ui_id(ctx,n.id)
    string_value_editor(a,g,n,ui.get_id(ctx,"inspector string value"),ui.layout_next(ctx))
    ui.pop_id(ctx)
    row(ctx,64)
    if e.character_node(n) { ui.text(ctx,"Enter one character in single quotes, such as 'A', '\\n', or '\\u96ea'.") }
    else if n.literal_source_mode { ui.text(ctx,"Include double quotes for escaped strings or backticks for raw strings. Escapes are decoded once; source spelling is preserved.") }
    else { ui.text(ctx,"Enter the string itself. Enable Odin literal spelling to enter quoted or raw source.") }
    if _,err:=e.literal_node_expression(n); err!="" { row(ctx,55); ui.text(ctx,err) }
    for socket in n.outputs { if socket.kind==.Value { row(ctx,20); ui.label(ctx,fmt.tprintf("out %s: %s",socket.name,socket.type_name)) } }
    row(ctx); if button(ctx,"Collapse / expand") { checkpoint(a); n.collapsed=!n.collapsed }
}
