package main

import "core:mem"
import "core:testing"
import e "../engine"
import gfx "../desktop"

@test
cut_follows_rendered_wire_and_loop_return :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=Editor{project=e.new_project(),canvas={0,0,1200,800}}
    defer clear_editor_history(&a)
    a.active_graph=e.create_graph(&a.project,"wire",".","main")
    g:=current_graph(&a)
    entry:=e.scope_by_id(g,g.root_scope).entry
    target:=e.create_node(&a.project,g,.Return,g.root_scope,{310,190})
    from,to:=e.node_by_id(g,entry),e.node_by_id(g,target)
    from.position={-340,-180}
    for loop in ([2]bool{false,true}) {
        if !testing.expect(t,e.connect_exec(&a.project,g,entry,target)=="" && len(g.links)==1) { return }
        g.links[0].loop_back=loop
        p:=socket_position(&a,g,from,g.links[0].from_socket,true)
        q:=socket_position(&a,g,to,g.links[0].to_socket,false)
        middle:=(p+q)*0.5
        cut:=gfx.Vector2{0,5}
        if loop {
            // A gesture across the hidden shortcut should leave the return intact.
            cut_links(&a,g,middle-cut,middle+cut)
            testing.expect(t,len(g.links)==1)
            path:=loop_back_path(&a,g,from,to,p,q)
            middle=(path[2]+path[3])*0.5
        }
        cut_links(&a,g,middle-cut,middle+cut)
        testing.expect(t,len(g.links)==0)
    }
}
