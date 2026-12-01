package main

import "core:fmt"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

variable_card :: proc(n:^e.Node) -> bool {
    return n!=nil && (n.kind==.Variable || n.kind==.Assign || n.kind==.Read || n.kind==.Declare)
}

variable_card_title :: proc(n:^e.Node) -> string {
    if n==nil { return "" }
    if n.kind==.Declare { return "Declare" }
    if n.kind==.Read { return "Read" }
    if n.kind==.Variable || n.kind==.Assign { return "Store" }
    return n.name
}

store_operation_label :: proc(n:^e.Node) -> string {
    if !e.is_store_node(n) { return "" }
    mode:=e.store_statement_mode(n)
    if mode==":" { return fmt.tprintf(": %s =",n.type_name) }
    return mode
}

variable_name_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> gfx.Rectangle {
    if canvas_folded_owner(a,g,n.id)!=0 { return folded_store_name_rect(a,g,n) }
    r:=node_rect(a,g,n)
    return {r.x+8*g.zoom,r.y+38*g.zoom,r.width-16*g.zoom,24*g.zoom}
}

variable_address_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> gfx.Rectangle {
    r:=node_rect(a,g,n)
    return {r.x+8*g.zoom,r.y+68*g.zoom,r.width-16*g.zoom,22*g.zoom}
}

variable_address_changed :: proc(a:^Editor,g:^e.Graph,n:^e.Node,enabled:bool) {
    if g.read_only || n.kind!=.Read || enabled==n.read_address { return }
    if enabled {
        error:=e.read_address_error(g,n)
        if error!="" { a.status=error; return }
    }
    checkpoint(a)
    canvas_cache_invalidate(a)
    error:=e.set_read_address(g,n.id,enabled)
    if error!="" { a.status=error; return }
    a.dirty=true; a.inspect_id=0
    a.status="Read outputs the variable's value; incompatible connections are highlighted"
    if enabled { a.status="Read outputs the variable's address; incompatible connections are highlighted" }
}

variable_address_ui :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    if g.read_only || n.kind!=.Read { return }
    ctx:=&a.ui; r:=variable_address_rect(a,g,n); mouse:=gfx.mouse_position()
    if gfx.contains(mouse,r) && gfx.contains(mouse,a.canvas) { a.node_control_hover=true }
    ui.layout_set_next(ctx,{i32(r.x),i32(r.y),i32(r.width),i32(r.height)},false)
    address:=n.read_address
    enabled:=address || e.read_address_error(g,n)==""
    if .CHANGE in ui.checkbox(ctx,"Address (&)",&address,enabled) { variable_address_changed(a,g,n,address) }
}

variable_name_ui :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    if g.read_only || !variable_card(n) { return }
    ctx:=&a.ui; r:=variable_name_rect(a,g,n); mouse:=gfx.mouse_position()
    if gfx.contains(mouse,r) && gfx.contains(mouse,a.canvas) { a.node_control_hover=true }
    id:=ui.get_id(ctx,"variable name")
    local:Text_Buffer; text_set(&local,n.name)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,widget_rect(r),"variable name")
    edit:=&a.node_name_edit
    same:=edit.graph==g.id && edit.node==n.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id}; same=true }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        canvas_cache_invalidate(a)
        a.memory_view.valid=false
        error:=e.record_variable_name(g,n.id,text_get(&local))
        a.dirty=true; a.inspect_id=0
        if error=="" { a.status="Variable name updated" } else { set_status(a,"Variable name: %s",error) }
    }
    if e.variable_name_error(n)!="" { ui.draw_box(ctx,{i32(r.x),i32(r.y),i32(r.width),i32(r.height)},{224,117,123,255}) }
}
