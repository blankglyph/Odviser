package main

import "core:mem"
import "core:testing"
import e "../engine"
import gfx "../desktop"

@test
compact_flow_preserves_world_layout_and_wire_targets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=Editor{canvas={20,40,800,500},viewing=true,view_key="body:test",view=canvas_cache_test_fixture(3)}
    g:=current_graph(&a); g.pan={13,-27}; g.zoom=.85
    call:=e.node_by_id(g,10); store:=e.node_by_id(g,14); next:=e.node_by_id(g,20)
    canvas_cache_prepare(&a,g); defer canvas_cache_invalidate(&a)
    normal:=node_rect(&a,g,call); spacing:=node_rect(&a,g,next).x-normal.x
    pan,zoom:=g.pan,g.zoom
    a.compact_visual_code=true
    r:=node_rect(&a,g,call)
    testing.expect(t,r.width<normal.width && node_rect(&a,g,next).x-r.x<spacing && node_rect(&a,g,next).x>r.x+r.width)
    for n in g.nodes {
        p:=screen_to_world(&a,g,world_to_screen(&a,g,n.position))
        testing.expect(t,abs(p.x-n.position.x)<0.001 && abs(p.y-n.position.y)<0.001)
    }
    row:=folded_store_rect(&a,g,store); port:=socket_position(&a,g,store,store.outputs[1].id,true)
    testing.expect(t,abs(row.y+row.height-(r.y+r.height))<0.001 && port.x==r.x+r.width && port.y==row.y+row.height/2)
    id,socket,output:=socket_at(&a,g,port)
    testing.expect(t,id==store.id && socket==store.outputs[1].id && output)
    testing.expect(t,node_at(&a,g,{row.x+8,port.y})==store.id)
    frame_graph(&a,false)
    for &n in g.nodes { if canvas_node_visible(&a,g,&n) {
        card:=node_rect(&a,g,&n)
        testing.expect(t,gfx.contains({card.x,card.y},a.canvas) && gfx.contains({card.x+card.width,card.y+card.height},a.canvas))
    } }
    g.pan,g.zoom=pan,zoom; a.compact_visual_code=false
    testing.expect(t,node_rect(&a,g,call)==normal && node_rect(&a,g,next).x-normal.x==spacing)
    a.compact_visual_code=true; a.view_mode=.Relationships
    testing.expect(t,canvas_horizontal_scale(&a)==1 && node_rect(&a,g,call).width==e.RELATION_NODE_WIDTH*g.zoom)
}
