package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

store_sidebar_node :: proc(a:^Editor) -> (g:^e.Graph,n:^e.Node) {
    g=current_graph(a)
    if g==nil || relation_view(a) { return }
    n=e.node_by_id(g,a.selected)
    if n==nil || (!e.is_store_node(n) && n.kind!=.Declare) { n=nil }
    return
}

store_sidebar_content_rect :: proc(a:^Editor) -> gfx.Rectangle {
    r:=graph_sidebar_rect(a)
    return {r.x+2,r.y+38,max(0,r.width-4),max(0,r.height-40)}
}

store_sidebar_after_change :: proc(a:^Editor,g:^e.Graph,id:e.Id,arrange:=false) {
    a.selected=id; clear(&a.selection); if id!=0 { a.selection[id]=true }
    a.inspect_id=0; a.node_input_edit={}; a.node_name_edit={}; a.node_type_edit={}
    if arrange { layout_procedure_scope(g,current_scope(a,g),e.flow_layout_width(g)) }
    a.dirty=true
}

// Each field checkpoints once per focus gesture. Invalid drafts are retained so
// the sidebar and generation diagnostics describe the same saved node project.
store_sidebar_name :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui; ui.layout_row(ctx,[]i32{46,-1},26); ui.label(ctx,"Name"); r:=ui.layout_next(ctx)
    if g.read_only { ui.read_only_field(ctx,r,n.name); return }
    id:=ui.get_id(ctx,"store row name"); local:Text_Buffer; text_set(&local,n.name)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,r); edit:=&a.node_name_edit
    same:=edit.graph==g.id && edit.node==n.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id} }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        error:=e.record_variable_name(g,n.id,text_get(&local)); a.dirty=true; a.inspect_id=0
        a.status="Store variable updated"; if error!="" { a.status=error }
    }
    if e.variable_name_error(n)!="" { ui.draw_box(ctx,r,{224,117,123,255}) }
}

store_sidebar_type :: proc(a:^Editor,g:^e.Graph,n:^e.Node,inferred:=false) {
    ctx:=&a.ui; label:="Type"; if inferred { label="Value type" }
    ui.layout_row(ctx,[]i32{68,-1},26); ui.label(ctx,label); r:=ui.layout_next(ctx)
    if g.read_only { ui.read_only_field(ctx,r,n.type_name); return }
    id:=ui.get_id(ctx,"store row type"); local:Text_Buffer; text_set(&local,n.type_name)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,r); edit:=&a.node_type_edit
    same:=edit.graph==g.id && edit.node==n.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id} }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        error:=e.record_store_type(g,n.id,text_get(&local)); a.dirty=true; a.inspect_id=0
        a.status="Store type updated; incompatible wires are highlighted"; if error!="" { a.status=error }
    }
    if e.declaration_type_text_error(n.type_name)!="" { ui.draw_box(ctx,r,{224,117,123,255}) }
}

store_sidebar_value :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui; socket:^e.Socket
    for &input in n.inputs { if input.kind==.Value { socket=&input; break } }
    if socket==nil { return }
    if node_input_linked(g,n,socket.id) {
        row(ctx,38); ui.text(ctx,fmt.tprintf("Value: connected %s input",socket.type_name)); return
    }
    ui.layout_row(ctx,[]i32{46,-1},26); ui.label(ctx,"Value"); r:=ui.layout_next(ctx)
    if g.read_only { ui.read_only_field(ctx,r,socket.default_value); return }
    ui_id(ctx,socket.id); defer ui.pop_id(ctx)
    id:=ui.get_id(ctx,"store row value"); local:Text_Buffer; text_set(&local,socket.default_value)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,r,"Enter value or connect a wire"); edit:=&a.node_input_edit
    same:=edit.graph==g.id && edit.node==n.id && edit.socket==socket.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id,socket=socket.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id,socket=socket.id} }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        error:=e.record_input_default(g,n.id,socket.id,text_get(&local))
        edit.text=local; edit.error=strings.clone(error); a.dirty=true; a.inspect_id=0
        a.status="Store value updated"; if error!="" { a.status=error }
    }
    if node_default_error(socket)!="" { ui.draw_box(ctx,r,{224,117,123,255}) }
}

store_sidebar_assignment_operator :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui; row(ctx,18); ui.label(ctx,"Assignment operator"); row(ctx,26); r:=ui.layout_next(ctx)
    if g.read_only { ui.read_only_field(ctx,r,n.operation); return }
    id:=ui.get_id(ctx,"store assignment operator"); local:Text_Buffer; text_set(&local,n.operation)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,r); edit:=&a.node_type_edit
    same:=edit.graph==g.id && edit.node==n.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id} }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        n.operation=strings.clone(text_get(&local)); a.dirty=true; a.inspect_id=0
        a.status="Assignment operator updated"; if e.store_assignment_operator(n)=="" { a.status="Unsupported assignment operator" }
    }
    if e.store_assignment_operator(n)=="" { ui.draw_box(ctx,r,{224,117,123,255}) }
}

store_sidebar_statement_preview :: proc(g:^e.Graph,id:e.Id) -> string {
    members:=e.store_statement_members(g,id); defer delete(members)
    if len(members)==0 { return "" }
    first:=e.node_by_id(g,members[0]); mode:=e.store_statement_mode(first)
    b:strings.Builder; strings.builder_init(&b,context.temp_allocator)
    homogeneous:=true; for member in members { if e.node_by_id(g,member).type_name!=first.type_name { homogeneous=false } }
    for member,index in members { if index>0 { strings.write_string(&b,", ") }; strings.write_string(&b,e.node_by_id(g,member).name) }
    switch mode {
    case "zero":
        type_name:=first.type_name; if !homogeneous { type_name="(individual types)" }
        strings.write_string(&b,fmt.tprintf(": %s",type_name))
    case ":":
        type_name:=first.type_name; if !homogeneous { type_name="(individual types)" }
        strings.write_string(&b,fmt.tprintf(": %s = ",type_name))
    case: strings.write_string(&b,fmt.tprintf(" %s ",mode))
    }
    if mode!="zero" {
        for member,index in members {
            if index>0 { strings.write_string(&b,", ") }
            n:=e.node_by_id(g,member); value:="<value>"
            for &socket in n.inputs { if socket.kind!=.Value { continue }
                if node_input_linked(g,n,socket.id) { value="<connected>" }
                else if socket.has_default {
                    expression,error:=e.input_default_expression(socket.type_name,socket.default_value)
                    value=error=="" ? expression : "<invalid value>"
                }; break
            }
            strings.write_string(&b,value)
        }
    }
    return strings.to_string(b)
}

store_sidebar_ui :: proc(a:^Editor) {
    g,n:=store_sidebar_node(a); r:=store_sidebar_content_rect(a)
    if n==nil || r.width<=0 || r.height<=0 { return }
    ctx:=&a.ui; if !panel(ctx,"Store sidebar",r,true) { return }; defer ui.end_window(ctx)
    members:=e.store_statement_members(g,n.id); defer delete(members)
    if len(members)==0 { return }
    ui_id(ctx,g.id); ui_id(ctx,members[0]); defer ui.pop_id(ctx); defer ui.pop_id(ctx)
    mode:=e.store_statement_mode(n)
    row(ctx,18); ui.label(ctx,"STATEMENT")
    modes:=[4]string{":=",":","=","zero"}
    labels:=[4]string{":= Infer type",": Type + value","= Assign",": Type (zero)"}
    for target,index in modes {
        if index%2==0 { columns(ctx,2,26) }
        if ui.action_button(ctx,labels[index],!g.read_only,mode==target) {
            if mode==target { return }
            id:=n.id; checkpoint(a); error:=e.record_store_mode(&a.project,g,id,target)
            if error=="" { store_sidebar_after_change(a,g,id); a.status="Store statement mode updated" } else { a.status=error }
            return
        }
    }
    if n.kind==.Assign && len(members)==1 { store_sidebar_assignment_operator(a,g,n) }
    row(ctx,46); ui.text(ctx,"Rows share one statement. All values are evaluated before any variable changes.")
    if g.read_only { row(ctx,42); ui.text(ctx,"Source statements are read-only. Their rows and values come from the code.") }
    row(ctx,26)
    if ui.action_button(ctx,"Add assignment row",!g.read_only) {
        id:=n.id; checkpoint(a); _,error:=e.add_store_assignment(&a.project,g,id)
        if error=="" { store_sidebar_after_change(a,g,id,true); a.status="Added a row to this Store statement" } else { a.status=error }
        return
    }
    for member,index in members {
        node:=e.node_by_id(g,member); if node==nil { continue }
        ui_id(ctx,member)
        ui.layout_row(ctx,[]i32{55,-1},24); ui.label(ctx,fmt.tprintf("ROW %d",index+1))
        if ui.action_button(ctx,fmt.tprintf("Remove row %d",index+1),!g.read_only && len(members)>1) {
            next:=members[0]; if next==member { next=members[1] }
            checkpoint(a); error:=e.remove_store_assignment(&a.project,g,member)
            if error=="" { store_sidebar_after_change(a,g,next,true); a.status="Removed the Store assignment row" } else { a.status=error }
            ui.pop_id(ctx); return
        }
        store_sidebar_name(a,g,node)
        if mode==":" || mode=="zero" || mode==":=" { store_sidebar_type(a,g,node,mode==":=") }
        else { row(ctx,20); ui.label(ctx,fmt.tprintf("Variable type: %s",node.type_name)) }
        if mode!="zero" { store_sidebar_value(a,g,node) }
        row(ctx,6); ui.label(ctx,""); ui.pop_id(ctx)
    }
    row(ctx,18); ui.label(ctx,"STATEMENT PREVIEW")
    row(ctx,62); ui.text(ctx,store_sidebar_statement_preview(g,n.id))
    row(ctx,40); ui.text(ctx,"Generate shows the complete Odin source, including connected expressions.")
}

store_statement_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui
    row(ctx,26); if button(ctx,"Store options (N sidebar)") { graph_sidebar_set_open(a,true) }
    row(ctx,68); ui.text(ctx,"Edit statement mode, variable names, types, values, and multi assignment rows in the Store sidebar.")
    row(ctx,64); ui.text(ctx,store_sidebar_statement_preview(g,n.id))
    if n.kind==.Assign {
        row(ctx,26); if button(ctx,"Choose stored variable...") { a.popup=.Variables }
        members:=e.store_statement_members(g,n.id); if len(members)==1 { store_sidebar_assignment_operator(a,g,n) }; delete(members)
    }
    if error:=e.variable_name_error(n); error!="" { row(ctx,44); ui.text(ctx,error) }
    for socket in n.inputs { if socket.kind==.Value {
        row(ctx,20); ui.label(ctx,fmt.tprintf("in %s: %s",socket.name,socket.type_name))
        if socket.has_default {
            row(ctx,24); ui_id(ctx,socket.id)
            clear_default:=button(ctx,fmt.tprintf("Require wire for %s",socket.name)); ui.pop_id(ctx)
            if clear_default { checkpoint(a); e.clear_input_default(g,n.id,socket.id); a.node_input_edit={}; a.dirty=true; a.status="Store input requires a value connection" }
        }
    } }
    for socket in n.outputs { if socket.kind==.Value { row(ctx,20); ui.label(ctx,fmt.tprintf("out %s: %s",socket.name,socket.type_name)) } }
    row(ctx,26); if button(ctx,"Collapse / expand") { checkpoint(a); n.collapsed=!n.collapsed }
}
