package main

import "core:fmt"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

declaration_type_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> gfx.Rectangle {
    r:=node_rect(a,g,n)
    return {r.x+8*g.zoom,r.y+68*g.zoom,r.width-16*g.zoom,24*g.zoom}
}

declaration_type_ui :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    if g.read_only || n.kind!=.Declare { return }
    ctx:=&a.ui; r:=declaration_type_rect(a,g,n); mouse:=gfx.mouse_position()
    if gfx.contains(mouse,r) && gfx.contains(mouse,a.canvas) { a.node_control_hover=true }
    id:=ui.get_id(ctx,"variable type")
    local:Text_Buffer; text_set(&local,n.type_name)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,widget_rect(r),"variable type")
    edit:=&a.node_type_edit
    same:=edit.graph==g.id && edit.node==n.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id}; same=true }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        a.memory_view.valid=false
        canvas_cache_invalidate(a)
        error:=e.record_declaration_type(g,n.id,text_get(&local))
        a.dirty=true; a.inspect_id=0
        if error=="" { a.status="Declared type updated; incompatible connections are highlighted" } else { set_status(a,"Declared type: %s",error) }
    }
    if e.declaration_type_error(n)!="" { ui.draw_box(ctx,{i32(r.x),i32(r.y),i32(r.width),i32(r.height)},{224,117,123,255}) }
}

variable_declaration_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui
    field(ctx,"Variable name",&a.edit_name); field(ctx,"Type",&a.edit_type)
    row(ctx); if button(ctx,"Apply declaration properties") {
        checkpoint(a)
        name_error:=e.record_variable_name(g,n.id,text_get(&a.edit_name))
        type_error:=e.record_declaration_type(g,n.id,text_get(&a.edit_type))
        a.node_name_edit={}; a.node_type_edit={}
        a.status="Variable declaration updated"
        if name_error!="" { a.status=name_error } else if type_error!="" { a.status=type_error }
    }
    if error:=e.variable_name_error(n); error!="" { row(ctx,44); ui.text(ctx,error) }
    if error:=e.declaration_type_error(n); error!="" { row(ctx,44); ui.text(ctx,error) }
    row(ctx,64); ui.text(ctx,"Declares a variable with its type's zero value. Connect exec and then to place the declaration in execution order. Read nodes access this variable's value or address.")
    for socket in n.outputs { if socket.kind==.Value { row(ctx,20); ui.label(ctx,fmt.tprintf("out %s: %s",socket.name,socket.type_name)) } }
    row(ctx); if button(ctx,"Collapse / expand") { checkpoint(a); n.collapsed=!n.collapsed }
}
