package main

import "core:fmt"
import e "../engine"
import gfx "../desktop"

folded_store_rect :: proc(a:^Editor,g:^e.Graph,store:^e.Node) -> gfx.Rectangle {
    owner:=canvas_folded_owner(a,g,store.id); call:=canvas_node_by_id(a,g,owner)
    if call==nil || call.collapsed { return {} }
    r:=node_rect(a,g,call)
    height:=e.flow_layout_node_height(call); if compact_flow(a) { height=compact_card_height(call) }
    if canvas_cache_matches(a,g) {
        index:=a.canvas_cache.folded_rows[store.id]
        return {r.x,r.y+(height+f32(index)*e.FOLDED_STORE_ROW_HEIGHT)*g.zoom,r.width,e.FOLDED_STORE_ROW_HEIGHT*g.zoom}
    }
    for id,index in canvas_folded_stores(a,g,call) { if id==store.id {
        return {r.x,r.y+(height+f32(index)*e.FOLDED_STORE_ROW_HEIGHT)*g.zoom,r.width,e.FOLDED_STORE_ROW_HEIGHT*g.zoom}
    } }
    return {}
}

folded_store_name_rect :: proc(a:^Editor,g:^e.Graph,store:^e.Node) -> gfx.Rectangle {
    r:=folded_store_rect(a,g,store)
    return {r.x+28*g.zoom,r.y+4*g.zoom,r.width-84*g.zoom,r.height-8*g.zoom}
}

draw_folded_stores :: proc(a:^Editor,g:^e.Graph,call:^e.Node) {
    for id in canvas_folded_stores(a,g,call) {
        store:=canvas_node_by_id(a,g,id); r:=folded_store_rect(a,g,store)
        color:=gfx.Color{24,31,41,255}; if a.selected==id || a.selection[id] { color={39,64,65,255} }
        gfx.fill_rect(r,color); gfx.line({r.x,r.y},{r.x+r.width,r.y},1,{57,67,83,255})
        size:=i32(max(10,13*g.zoom)); if g.read_only { size=max(size,12) }
        if compact_flow(a) {
            if g.zoom>=0.55 {
                label:=fmt.tprintf("Store %s",store.name); font:=i32(max(8,12*g.zoom))
                draw_text(fit_text(label,r.width-16*g.zoom,font),r.x+6*g.zoom,r.y+(r.height-f32(font))/2,font,ink)
            }
            for socket in store.outputs { if socket.kind==.Value { gfx.connector_dot(socket_position(a,g,store,socket.id,true),max(2,4*g.zoom),arrow_width(g.zoom,false)+1.5,socket_color(socket)) } }
            continue
        }
        op:=store_operation_label(store)
        draw_text(op,r.x+6*g.zoom,r.y+(r.height-f32(size))/2,size,muted)
        name:=folded_store_name_rect(a,g,store)
        if g.read_only || g.zoom<0.65 { draw_text(fit_text(store.name,name.width-8*g.zoom,size),name.x+4*g.zoom,name.y+(name.height-f32(size))/2,size,ink) }
        label:=fmt.tprintf(": %s",store.type_name)
        draw_text(fit_text(label,47*g.zoom,size),r.x+r.width-51*g.zoom,r.y+(r.height-f32(size))/2,size,muted)
        for socket in store.outputs { if socket.kind==.Value { gfx.connector_dot(socket_position(a,g,store,socket.id,true),5*g.zoom,arrow_width(g.zoom,false),socket_color(socket)) } }
    }
}

set_call_stores_expanded :: proc(a:^Editor,g:^e.Graph,call:^e.Node,expanded:bool) {
    if call==nil || call.kind!=.Call || call.stores_expanded==expanded { return }
    if g.read_only { store_view(a) }
    checkpoint(a); call.stores_expanded=expanded
    layout_procedure_scope(g,current_scope(a,g),e.flow_layout_width(g))
    a.inspect_id=0; a.node_name_edit={}; a.dirty=true
    if g.read_only { store_view(a) }
    if expanded { a.status="Assignments expanded into ordered Store nodes" } else { a.status="Assignments attached to their call; execution order is preserved" }
}

call_store_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    owner:=e.call_store_owner(g,n.id); call:=n
    if owner!=0 { call=e.node_by_id(g,owner) }
    if call==nil || call.kind!=.Call || len(e.call_store_candidates(g,call))==0 { return }
    ctx:=&a.ui; row(ctx,26); label:="Expand assignments"; if call.stores_expanded { label="Collapse assignments" }
    if button(ctx,label) { set_call_stores_expanded(a,g,call,!call.stores_expanded) }
}

// UI insertion follows the selected arm's lexical scope, while wiring existing
// nodes never reassigns their scope.
pending_add_scope :: proc(a:^Editor,g:^e.Graph) -> e.Id {
    source:=e.node_by_id(g,a.pending_node)
    if source!=nil && a.pending_output {
        socket:=e.socket_by_id(source,a.pending_socket,true)
        if socket!=nil && socket.kind==.Execution {
            if source.kind==.Branch { for arm in source.branch_arms { if arm.output_socket==socket.id { if arm.scope!=0 { return arm.scope }; return source.scope } } }
            return source.scope
        }
    }
    if source!=nil && !a.pending_output { socket:=e.socket_by_id(source,a.pending_socket,false); if socket!=nil && socket.kind==.Execution { return source.scope } }
    return current_scope(a,g)
}
