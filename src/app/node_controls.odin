package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Zero selects the default size. Source text uses the monospace face.
ui_font_size :: proc(font:ui.Font) -> i32 {
    switch uintptr(font) {
    case SOURCE_VIEW_FONT_TAG,EMPHASIS_FONT_TAG,ITALIC_FONT_TAG,BOLD_ITALIC_FONT_TAG: return 16
    case HEADING_FONT_TAG: return 18
    case TITLE_FONT_TAG: return 24
    case SUBTITLE_FONT_TAG: return 20
    }
    size:=i32(uintptr(font)); if size==0 { return 16 }; return clamp(size,9,30)
}

operator_card :: proc(n:^e.Node) -> bool {
    return e.is_operator_node(n)
}

node_input_linked :: proc(g:^e.Graph,n:^e.Node,socket:e.Id,a:^Editor=nil) -> bool {
    if a!=nil && canvas_cache_matches(a,g) { return a.canvas_cache.linked_inputs[{n.id,socket}] }
    for link in g.links { if link.to_node==n.id && link.to_socket==socket { return true } }; return false
}

node_default_error :: proc(socket:^e.Socket) -> string {
    if !socket.has_default { return "" }
    allocator:=context.allocator; context.allocator=context.temp_allocator; defer { context.allocator=allocator }
    _,error:=e.input_default_expression(socket.type_name,socket.default_value); return error
}

node_typed_socket_label :: proc(socket:e.Socket,width:f32,size:i32) -> string {
    full:=fmt.tprintf("%s: %s",socket.name,socket.type_name)
    measured:=gfx.measure(ui_font,full,f32(size)).x
    if measured<=width { return full }
    type_width:=gfx.measure(ui_font,socket.type_name,f32(size)).x
    separator_width:=gfx.measure(ui_font,": ",f32(size)).x
    name:=fit_text(socket.name,width-type_width-separator_width,size)
    if name=="" { return fit_text(socket.type_name,width,size) }
    return fmt.tprintf("%s: %s",name,socket.type_name)
}

node_default_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node,index:int) -> gfx.Rectangle {
    r:=node_rect(a,g,n); label_width:=f32(42)
    if operator_card(n) { label_width=25 }
    else if index>=0 && index<len(n.inputs) {
        font_size:=i32(max(10,13*g.zoom))
        measured:=gfx.measure(ui_font,n.inputs[index].name,f32(font_size)).x/g.zoom
        label_width=clamp(measured+20,36,max(36,r.width/g.zoom/2-44))
    }
    return {r.x+label_width*g.zoom,r.y+(e.flow_node_socket_offset(n)+f32(index)*24-10)*g.zoom,max(22*g.zoom,r.width/2-(label_width+8)*g.zoom),20*g.zoom}
}

node_operator_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node,control:int) -> gfx.Rectangle {
    r:=node_rect(a,g,n)
    if control==2 { return {r.x+8*g.zoom,r.y+66*g.zoom,r.width-16*g.zoom,24*g.zoom} }
    left:=r.x+8*g.zoom; if control==1 { left=r.x+r.width/2+4*g.zoom }
    return {left,r.y+38*g.zoom,r.width/2-12*g.zoom,24*g.zoom}
}

operator_input_types :: proc(n:^e.Node) -> (a,b:string) {
    return e.operator_input_type(n,0),e.operator_input_type(n,1)
}

operator_label :: proc(n:^e.Node) -> string {
    return e.operator_label(e.operator_key(n))
}

open_operator_menu :: proc(a:^Editor,n:^e.Node,which:int) {
    a.operator_node=n.id; a.selected=n.id; clear(&a.selection); a.selection[n.id]=true; a.inspect_id=0
    if which==2 { a.popup=.OperatorOperation } else { a.popup=.OperatorType; a.operator_type_b=which==1 }
    text_set(&a.operator_query,""); ui.set_focus(&a.ui,0)
}

node_controls_visible :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> bool {
    return !relation_view(a) && !n.collapsed && n.kind!=.Frame && g.zoom>=0.65 && canvas_node_visible(a,g,n) && gfx.overlaps(node_rect(a,g,n),a.canvas)
}

definition_control_at :: proc(a:^Editor,g:^e.Graph,mouse:gfx.Vector2) -> bool {
    if len(g.nodes)==0 || g.nodes[0].collapsed || g.zoom<0.65 { return false }
    if type_root_view(a) {
        return gfx.contains(mouse,type_view_name_rect(a)) || gfx.contains(mouse,type_view_table_rect(a))
    }
    if import_root_view(a) {
        return gfx.contains(mouse,import_view_field_rect(a)) || gfx.contains(mouse,import_view_field_rect(a,true)) ||
            gfx.contains(mouse,import_view_required_rect(node_rect(a,g,&g.nodes[0]),g.zoom))
    }
    return false
}

node_controls_ui :: proc(a:^Editor) {
    a.node_control_hover=false
    if compact_flow(a) { return }
    if type_root_view(a) || import_root_view(a) {
        mouse:=gfx.mouse_position()
        if g:=current_graph(a); g!=nil && gfx.contains(mouse,a.canvas) { a.node_control_hover=definition_control_at(a,g,mouse) }
        if type_root_view(a) { type_view_controls_ui(a) } else { import_view_controls_ui(a) }
        return
    }
    g:=current_graph(a); if g==nil || relation_view(a) || g.read_only { return }
    canvas_cache_prepare(a,g); defer canvas_cache_invalidate(a)
    ctx:=&a.ui; rect:=ui.Rect{i32(a.canvas.x),i32(a.canvas.y),i32(a.canvas.width),i32(a.canvas.height)}
    cnt:=ui.get_container(ctx,"Node controls"); cnt.rect=rect
    if !ui.begin_window(ctx,"Node controls",rect,{.NO_FRAME,.NO_CLOSE,.NO_RESIZE,.NO_TITLE,.NO_SCROLL}) { return }; defer ui.end_window(ctx)
    previous_font:=ctx.style.font; previous_padding:=ctx.style.padding; defer { ctx.style.font=previous_font; ctx.style.padding=previous_padding }
    ctx.style.font=ui.Font(uintptr(i32(clamp(13*g.zoom,10,22)))); ctx.style.padding=3
    mouse:=gfx.mouse_position()
    for &n in g.nodes {
        if !node_controls_visible(a,g,&n) { continue }
        ui_id(ctx,n.id)
        for id in canvas_folded_stores(a,g,&n) { store:=canvas_node_by_id(a,g,id); ui_id(ctx,id); variable_name_ui(a,g,store); ui.pop_id(ctx) }
        if variable_card(&n) { variable_name_ui(a,g,&n); variable_address_ui(a,g,&n); declaration_type_ui(a,g,&n) }
        if e.text_literal_node(&n) { string_value_ui(a,g,&n) }
        if operator_card(&n) {
            type_a,type_b:=operator_input_types(&n)
            labels:=[3]string{fmt.tprintf("A: %s v",type_a),fmt.tprintf("B: %s v",type_b),fmt.tprintf("%s v",operator_label(&n))}
            for label,index in labels {
                r:=node_operator_rect(a,g,&n,index)
                if gfx.contains(mouse,r) && gfx.contains(mouse,a.canvas) { a.node_control_hover=true }
                ui.layout_set_next(ctx,{i32(r.x),i32(r.y),i32(r.width),i32(r.height)},false)
                ui_id(ctx,index)
                if .SUBMIT in ui.button(ctx,fit_text(label,r.width-6,ui_font_size(ctx.style.font))) { open_operator_menu(a,&n,index) }
                ui.pop_id(ctx)
            }
        }
        for &socket,index in n.inputs {
            if socket.kind!=.Value || node_input_linked(g,&n,socket.id,a) { continue }
            r:=node_default_rect(a,g,&n,index)
            if !gfx.overlaps(r,a.canvas) { continue }
            if gfx.contains(mouse,r) && gfx.contains(mouse,a.canvas) { a.node_control_hover=true }
            ui_id(ctx,socket.id); id:=ui.get_id(ctx,"default")
            edit:=&a.node_input_edit
            same:=edit.graph==g.id && edit.node==n.id && edit.socket==socket.id
            local:Text_Buffer; text_set(&local,socket.default_value)
            placeholder:=socket.type_name
            if socket.type_name=="string" && socket.has_default { placeholder="\"\"" }
            result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,widget_rect(r),placeholder)
            if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) {
                edit^={graph=g.id,node=n.id,socket=socket.id}; same=true
            }
            if .CHANGE in result {
                if !same { edit^={graph=g.id,node=n.id,socket=socket.id}; same=true }
                if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
                a.memory_view.valid=false
                error:=e.record_input_default(g,n.id,socket.id,text_get(&local))
                edit.text=local; edit.error=strings.clone(error); a.dirty=true
                if error!="" { set_status(a,"%s input: %s",socket.name,error) } else { a.status="Input value updated" }
            }
            error:=node_default_error(&socket)
            if error!="" { ui.draw_box(ctx,{i32(r.x),i32(r.y),i32(r.width),i32(r.height)},{224,117,123,255}) }
            ui.pop_id(ctx)
        }
        ui.pop_id(ctx)
    }
}

operator_menu_ui :: proc(a:^Editor) {
    g:=current_graph(a); if g==nil || g.read_only { close_popup(a); return }
    n:=e.node_by_id(g,a.operator_node); if n==nil || !operator_card(n) { close_popup(a); return }
    ctx:=&a.ui; type_a,type_b:=operator_input_types(n)
    if a.popup==.OperatorOperation {
        row(ctx,22); ui.label(ctx,fmt.tprintf("%s / %s + %s",e.operator_family(type_a),type_a,type_b))
        field(ctx,"Search operations",&a.operator_query)
        for choice in e.operator_choices(type_a,type_b) {
            if !e.fuzzy_match(text_get(&a.operator_query),choice.label) { continue }
            row(ctx,26); ui_id(ctx,choice.key); clicked:=button(ctx,choice.label); ui.pop_id(ctx)
            if clicked { checkpoint(a); a.status=e.configure_operator(&a.project,g,n.id,type_a,choice.key,type_b); a.inspect_id=0; a.node_input_edit={}; close_popup(a); return }
        }
        row(ctx,46); ui.text(ctx,"Operations are filtered by both input types. Use a Cast node when an operation requires matching types.")
    } else {
        label:="A input type"; if a.operator_type_b { label="B input type" }
        row(ctx,22); ui.label(ctx,label); field(ctx,"Search types",&a.operator_query)
        for type_name in e.operator_type_choices() {
            if !e.fuzzy_match(text_get(&a.operator_query),type_name) { continue }
            row(ctx,24); ui_id(ctx,type_name); clicked:=button(ctx,fmt.tprintf("%s / %s",type_name,e.operator_family(type_name))); ui.pop_id(ctx)
            if clicked {
                operation:=e.operator_key(n); next_a,next_b:=type_a,type_b
                if a.operator_type_b { next_b=type_name } else { next_a=type_name; next_b=type_name }
                choices:=e.operator_choices(next_a,next_b)
                available:=false; for choice in choices { if choice.key==operation { available=true } }
                if len(choices)==0 { a.status="These input types have no compatible operation. Change A first or use a Cast node."; return }
                if !available {
                    previous,_:=e.operator_definition(operation); operation=choices[0].key
                    found:=false
                    for choice in choices { if choice.arity==previous.arity { operation=choice.key; found=true; break } }
                    if !found { for choice in choices { if choice.arity==2 { operation=choice.key; break } } }
                }
                checkpoint(a); a.status=e.configure_operator(&a.project,g,n.id,next_a,operation,next_b); a.inspect_id=0; a.node_input_edit={}; close_popup(a); return
            }
        }
    }
}

operator_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui; type_a,type_b:=operator_input_types(n)
    row(ctx,22); ui.label(ctx,e.operator_family(type_a))
    row(ctx,26); if button(ctx,fmt.tprintf("A input: %s v",type_a)) { open_operator_menu(a,n,0) }
    row(ctx,26); if button(ctx,fmt.tprintf("B input: %s v",type_b)) { open_operator_menu(a,n,1) }
    row(ctx,26); if button(ctx,fmt.tprintf("Operation: %s v",operator_label(n))) { open_operator_menu(a,n,2) }
    row(ctx,44); ui.text(ctx,"Click an unused input's text field on the node to enter a value. Connecting a wire hides that value; removing the wire reveals it again.")
    for socket in n.inputs { if socket.kind==.Value {
        row(ctx,22); state:="unused"; if node_input_linked(g,n,socket.id) { state="linked" }; ui.label(ctx,fmt.tprintf("%s: %s (%s)",socket.name,socket.type_name,state))
        if socket.has_default { row(ctx,24); ui_id(ctx,socket.id); clicked:=button(ctx,fmt.tprintf("Require wire for %s",socket.name)); ui.pop_id(ctx); if clicked { checkpoint(a); e.clear_input_default(g,n.id,socket.id); a.node_input_edit={} } }
    } }
    for socket in n.outputs { if socket.kind==.Value { row(ctx,22); ui.label(ctx,fmt.tprintf("out %s: %s",socket.name,socket.type_name)) } }
    row(ctx,26); if button(ctx,"Collapse / expand") { checkpoint(a); n.collapsed=!n.collapsed }
}
