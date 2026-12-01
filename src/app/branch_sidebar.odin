package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

branch_sidebar_branch :: proc(a:^Editor) -> (g:^e.Graph,n:^e.Node) {
    g=current_graph(a)
    if g==nil || relation_view(a) { return }
    n=e.node_by_id(g,a.selected)
    if n==nil || n.kind!=.Branch { n=nil }
    return
}

branch_sidebar_content_rect :: proc(a:^Editor) -> gfx.Rectangle {
    r:=graph_sidebar_rect(a)
    return {r.x+2,r.y+38,max(0,r.width-4),max(0,r.height-40)}
}

branch_sidebar_arm_name :: proc(n:^e.Node,index:int) -> string {
    allocator:=context.allocator; context.allocator=context.temp_allocator; defer { context.allocator=allocator }
    return e.branch_arm_name(n,index)
}

branch_sidebar_focus_arm :: proc(a:^Editor,g:^e.Graph,n:^e.Node,index:int) {
    if index<0 || index>=len(n.branch_arms) { return }
    scope:=n.branch_arms[index].scope
    if e.scope_by_id(g,scope)==nil { return }
    append(&a.navigation,capture_navigation(a,g,entered_scope=scope))
    a.scope=scope; a.selected=0; a.inspect_id=0; clear(&a.selection)
    frame_procedure_flow(a)
    set_status(a,"Entered %s branch; Back returns to its If / Else node.",branch_sidebar_arm_name(n,index))
}

branch_sidebar_after_change :: proc(a:^Editor,g:^e.Graph,id:e.Id) {
    a.selected=id; clear(&a.selection); a.selection[id]=true
    a.inspect_id=0; a.node_input_edit={}
    layout_procedure_scope(g,current_scope(a,g),e.flow_layout_width(g))
    a.dirty=true
}

// Conditions use the same typed default editor as value sockets on a card.
// Connecting a bool wire takes priority while keeping the entered default.
branch_sidebar_condition :: proc(a:^Editor,g:^e.Graph,n:^e.Node,socket:^e.Socket) {
    ctx:=&a.ui
    if socket==nil { return }
    row(ctx,20)
    if node_input_linked(g,n,socket.id) { ui.label(ctx,"Condition: connected bool input"); return }
    ui.label(ctx,"Condition: bool")
    row(ctx,26); r:=ui.layout_next(ctx)
    if g.read_only {
        value:=socket.default_value; if !socket.has_default { value="Connect a bool input" }
        ui.read_only_field(ctx,r,value)
        return
    }
    ui_id(ctx,socket.id); defer ui.pop_id(ctx)
    id:=ui.get_id(ctx,"branch condition")
    local:Text_Buffer; text_set(&local,socket.default_value)
    result:=ui.textbox_raw(ctx,local.bytes[:],&local.length,id,r)
    edit:=&a.node_input_edit
    same:=edit.graph==g.id && edit.node==n.id && edit.socket==socket.id
    if ctx.focus_id==id && (!same || .LEFT in ctx.mouse_pressed_bits) { edit^={graph=g.id,node=n.id,socket=socket.id}; same=true }
    if .CHANGE in result {
        if !same { edit^={graph=g.id,node=n.id,socket=socket.id} }
        if !edit.checkpointed { checkpoint(a); edit.checkpointed=true }
        error:=e.record_input_default(g,n.id,socket.id,text_get(&local))
        edit.text=local; edit.error=strings.clone(error); a.dirty=true
        a.status="Branch condition updated"; if error!="" { set_status(a,"%s: %s",socket.name,error) }
    }
    if node_default_error(socket)!="" { ui.draw_box(ctx,r,{224,117,123,255}) }
    if local.length==0 && ctx.focus_id!=id { ui.draw_text(ctx,ctx.style.font,"true / false",{r.x+4,r.y+(r.h-ctx.text_height(ctx.style.font))/2},{muted.r,muted.g,muted.b,muted.a}) }
}

branch_sidebar_ui :: proc(a:^Editor) {
    g,n:=branch_sidebar_branch(a)
    r:=branch_sidebar_content_rect(a)
    if n==nil || r.width<=0 || r.height<=0 { return }
    ctx:=&a.ui
    if !panel(ctx,"If / Else sidebar",r,true) { return }; defer ui.end_window(ctx)
    ui_id(ctx,g.id); ui_id(ctx,n.id); defer ui.pop_id(ctx); defer ui.pop_id(ctx)
    row(ctx,46); ui.text(ctx,"The first true condition runs its branch. Else runs when all conditions are false.")
    row(ctx,38); ui.text(ctx,"Each branch's last statement flows directly into the shared continuation.")
    if g.read_only { row(ctx,42); ui.text(ctx,"Source branches are read-only. Their conditions and node trees come from the code.") }
    row(ctx,26)
    if ui.action_button(ctx,"Add else if",!g.read_only) {
        id:=n.id; checkpoint(a)
        _,error:=e.add_branch_elif(&a.project,g,id)
        if error=="" { branch_sidebar_after_change(a,g,id); a.status="Added an else if condition and execution branch" }
        else { a.status=error }
        return
    }
    for arm,index in n.branch_arms {
        ui_id(ctx,arm.output_socket)
        row(ctx,24); ui.label(ctx,branch_sidebar_arm_name(n,index))
        if arm.condition_socket!=0 { branch_sidebar_condition(a,g,n,e.socket_by_id(n,arm.condition_socket,false)) }
        row(ctx,26)
        focus:=button(ctx,fmt.tprintf("Enter %s tree",branch_sidebar_arm_name(n,index)))
        if focus { branch_sidebar_focus_arm(a,g,n,index); ui.pop_id(ctx); return }
        if index>0 && arm.condition_socket!=0 {
            row(ctx,26)
            if ui.action_button(ctx,fmt.tprintf("Remove else if %d",index),!g.read_only) {
                if !e.branch_scope_is_empty(g,arm.scope) || !e.branch_scope_is_empty(g,arm.condition_scope) {
                    a.status="Remove the nodes in this branch before removing the branch"
                    ui.pop_id(ctx); return
                }
                id:=n.id; checkpoint(a)
                error:=e.remove_branch_elif(g,id,index)
                if error=="" { branch_sidebar_after_change(a,g,id); a.status="Removed the empty else if branch" }
                else { a.status=error }
                ui.pop_id(ctx); return
            }
        }
        row(ctx,8); ui.label(ctx,"")
        ui.pop_id(ctx)
    }
    if !e.branch_has_else(n) { row(ctx,38); ui.text(ctx,"No Else branch: false conditions go directly to the continuation.") }
}

branch_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui
    row(ctx,24); ui.label(ctx,"If / Else")
    row(ctx,64); ui.text(ctx,"Each condition has its own execution output and node tree. The paths meet at the next statement after the branch.")
    row(ctx,26)
    if button(ctx,"Branch options (N sidebar)") { graph_sidebar_set_open(a,true) }
    for arm,index in n.branch_arms {
        row(ctx,22); ui.label(ctx,branch_sidebar_arm_name(n,index))
        if arm.condition_socket!=0 {
            socket:=e.socket_by_id(n,arm.condition_socket,false)
            label:="Condition: bool"
            if socket!=nil && node_input_linked(g,n,socket.id) { label="Condition: connected bool" }
            else if socket!=nil && socket.has_default { label=fmt.tprintf("Condition: %s",socket.default_value) }
            row(ctx,20); ui.label(ctx,label)
        }
    }
    if g.read_only {
        row(ctx,44); ui.text(ctx,"Source branch options are read-only.")
        if n.source.file!="" { source_location_preview(a,n.source); row(ctx,26); if button(ctx,"Show source file") { open_source(a,n.source) } }
    }
}
