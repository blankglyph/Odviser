package main

import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import e "../engine"

canvas_cache_test_fixture :: proc(count:int) -> e.Graph {
    g:=e.Graph{id=1,root_scope=2,zoom=1}
    append(&g.scopes,e.Scope{id=2,entry=3})
    entry:=e.Node{id=3,scope=2,kind=.Entry}
    append(&entry.outputs,e.Socket{id=4,kind=.Execution,name="then"}); append(&g.nodes,entry)
    previous,previous_socket:=e.Id(3),e.Id(4)
    for i in 0..<count {
        id:=e.Id(10+i*10)
        call:=e.Node{id=id,scope=2,kind=.Call,name="phase",position={f32(i)*400,0}}
        append(&call.inputs,e.Socket{id=id+1,kind=.Execution,name="before"})
        append(&call.outputs,e.Socket{id=id+2,kind=.Execution,name="then"},e.Socket{id=id+3,kind=.Value,name="result",type_name="i32"})
        store:=e.Node{id=id+4,scope=2,kind=.Variable,name="result",type_name="i32",position=call.position}
        append(&store.inputs,e.Socket{id=id+5,kind=.Execution,name="before"},e.Socket{id=id+6,kind=.Value,name="value",type_name="i32"})
        append(&store.outputs,e.Socket{id=id+7,kind=.Execution,name="then"},e.Socket{id=id+8,kind=.Value,name="value",type_name="i32"})
        append(&g.nodes,call,store)
        append(&g.links,e.Link{id=e.Id(len(g.links)+1),from_node=previous,from_socket=previous_socket,to_node=call.id,to_socket=id+1})
        append(&g.links,e.Link{id=e.Id(len(g.links)+1),from_node=call.id,from_socket=id+2,to_node=store.id,to_socket=id+5})
        append(&g.links,e.Link{id=e.Id(len(g.links)+1),from_node=call.id,from_socket=id+3,to_node=store.id,to_socket=id+6})
        previous,previous_socket=store.id,id+7
    }
    return g
}

canvas_cache_test_projection :: proc(t:^testing.T,a:^Editor,g:^e.Graph) {
    canvas_cache_prepare(a,g); defer canvas_cache_invalidate(a)
    for scope in g.scopes {
        expected:=scope.id==current_scope(a,g)
        if !relation_view(a) { expected=e.flow_scope_visible(g,scope.id,current_scope(a,g)) }
        testing.expectf(t,canvas_scope_visible(a,g,scope.id)==expected,"Scope %d keeps its visibility",scope.id)
    }
    for &n in g.nodes {
        testing.expect(t,canvas_node_by_id(a,g,n.id)==e.node_by_id(g,n.id))
        expected:=canvas_scope_visible(a,g,n.scope) && (relation_view(a) || e.flow_node_visible(g,&n))
        testing.expectf(t,canvas_node_visible(a,g,&n)==expected,"Node %d keeps its visibility",n.id)
        if relation_view(a) { continue }
        testing.expectf(t,canvas_folded_owner(a,g,n.id)==e.folded_store_owner(g,n.id),"Store %d keeps its owner",n.id)
        actual:=canvas_folded_stores(a,g,&n); expected_stores:=e.folded_call_stores(g,&n)
        testing.expectf(t,len(actual)==len(expected_stores),"Call %d keeps its folded rows",n.id)
        for id,index in actual { if index<len(expected_stores) { testing.expect(t,id==expected_stores[index]) } }
        if owner:=e.folded_store_owner(g,n.id); owner!=0 {
            call:=e.node_by_id(g,owner); expected_row:=-1
            for id,index in e.folded_call_stores(g,call) { if id==n.id { expected_row=index; break } }
            row:=folded_store_rect(a,g,&n)
            testing.expect(t,row.y==world_to_screen(a,g,call.position).y+(e.flow_layout_node_height(call)+f32(expected_row)*e.FOLDED_STORE_ROW_HEIGHT)*g.zoom)
        }
        for socket in n.inputs { testing.expect(t,node_input_linked(g,&n,socket.id,a)==node_input_linked(g,&n,socket.id)) }
        if n.kind!=.Source && n.kind!=.Frame { testing.expect(t,node_rect(a,g,&n).height==e.flow_display_node_height(g,&n)*g.zoom) }
    }
    if !relation_view(a) { for link in g.links { testing.expect(t,canvas_folded_link(a,g,link)==e.folded_internal_link(g,link)) } }
}

@test
canvas_cache_preserves_folding_visibility_and_link_rules :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    g:=canvas_cache_test_fixture(12); a:=new(Editor)
    branch:=e.Node{id=9000,scope=2,kind=.Branch}
    append(&branch.branch_arms,e.Branch_Arm{scope=9001},e.Branch_Arm{scope=9002,condition_scope=9003})
    append(&g.nodes,branch,e.Node{id=9004,scope=9001,kind=.Entry},e.Node{id=9005,scope=9003,kind=.Literal})
    append(&g.scopes,e.Scope{id=9001,parent=2,owner=9000,entry=9004},e.Scope{id=9002,parent=2,owner=9000},e.Scope{id=9003,parent=2,owner=9000})
    canvas_cache_test_projection(t,a,&g)
    e.node_by_id(&g,9000).collapsed=true
    e.node_by_id(&g,10).stores_expanded=true
    g.links[5].broken=true
    canvas_cache_test_projection(t,a,&g)
    a.scope=9001; canvas_cache_test_projection(t,a,&g)
    for i in 0..<len(g.nodes)/2 { j:=len(g.nodes)-1-i; g.nodes[i],g.nodes[j]=g.nodes[j],g.nodes[i] }
    for i in 0..<len(g.scopes)/2 { j:=len(g.scopes)-1-i; g.scopes[i],g.scopes[j]=g.scopes[j],g.scopes[i] }
    canvas_cache_test_projection(t,a,&g)
    a.scope=0; g.read_only=true; canvas_cache_test_projection(t,a,&g)
    e.scope_by_id(&g,9001).parent=9002; e.scope_by_id(&g,9002).parent=9001
    e.node_by_id(&g,9000).collapsed=false; canvas_cache_test_projection(t,a,&g)
    a.viewing=true; a.view_mode=.Relationships; canvas_cache_test_projection(t,a,&g)
}

@test
switch_cases_are_visible_on_the_parent_canvas_and_back_restores_case_tests :: proc(t:^testing.T) {
    a:=Editor{viewing=true,view_mode=.VisualCode,view_key="body:switch"}
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
    a.selection=make(map[e.Id]bool)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/switch_ternary_assertion"),&e.Config{})
    for &entry in catalog.entries { if entry.name=="types" && entry.kind==.Procedure { a.view=e.body_projection(&entry,&catalog); break } }
    g:=&a.view
    selector,arm:^e.Node
    for &n in g.nodes { if n.kind==.TypeSwitch { selector=&n; break } }
    testing.expect(t,selector!=nil); if selector==nil { return }
    for &n in g.nodes { if n.scope==selector.body_scope && n.kind==.SwitchCase { arm=&n; break } }
    testing.expect(t,arm!=nil); if arm==nil { return }
    a.scope=g.root_scope; a.selected=selector.id
    canvas_cache_prepare(&a,g)
    first:=e.node_by_id(g,e.scope_exec_start(g,arm.body_scope))
    testing.expect(t,canvas_node_visible(&a,g,first) && !canvas_node_visible(&a,g,arm))
    selector.collapsed=true; canvas_cache_prepare(&a,g)
    testing.expect(t,!canvas_node_visible(&a,g,first))
    selector.collapsed=false; canvas_cache_invalidate(&a)
    enter_selected(&a,g,false)
    testing.expect(t,a.scope==selector.body_scope && canvas_node_visible(&a,g,arm))
    a.selected=arm.id
    enter_selected(&a,g,false)
    testing.expect(t,a.scope==arm.body_scope && canvas_node_visible(&a,g,first))
    go_parent(&a)
    testing.expect(t,a.scope==selector.body_scope && a.selected==arm.id)
    go_parent(&a)
    testing.expect(t,a.scope==g.root_scope && a.selected==selector.id && len(a.navigation)==0)
}

@test
canvas_cache_preserves_first_folded_row_for_cyclic_store_chains :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    g:=canvas_cache_test_fixture(3); a:=new(Editor)
    g.links[3].to_node=14; g.links[3].to_socket=15
    canvas_cache_test_projection(t,a,&g)
    append(&g.nodes,g.nodes[1])
    canvas_cache_prepare(a,&g); testing.expect(t,!canvas_cache_matches(a,&g))
    testing.expect(t,canvas_node_by_id(a,&g,10)==e.node_by_id(&g,10))
    canvas_cache_test_projection(t,a,&g)
}

@test
canvas_cache_rejects_replaced_graph_storage_and_expired_passes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    g:=canvas_cache_test_fixture(3); a:=new(Editor)
    canvas_cache_prepare(a,&g); testing.expect(t,canvas_cache_matches(a,&g))
    append(&g.nodes,e.Node{id=9999,scope=2,kind=.Literal})
    testing.expect(t,!canvas_cache_matches(a,&g)); testing.expect(t,canvas_node_by_id(a,&g,9999)!=nil)
    canvas_cache_prepare(a,&g); a.scope=999; testing.expect(t,!canvas_cache_matches(a,&g))
    a.scope=0; canvas_cache_prepare(a,&g)
    canvas_cache_invalidate(a); g.links[2].broken=true
    testing.expect(t,canvas_folded_owner(a,&g,14)==0)
    canvas_cache_prepare(a,&g); testing.expect(t,canvas_folded_owner(a,&g,14)==0)
    g=canvas_cache_test_fixture(3)
    testing.expect(t,!canvas_cache_matches(a,&g))
    canvas_cache_prepare(a,&g); canvas_cache_invalidate(a); testing.expect(t,!canvas_cache_matches(a,&g))
}

canvas_cache_test_workload :: proc(a:^Editor,g:^e.Graph,cached:bool) -> f32 {
    if cached { canvas_cache_prepare(a,g) }; defer canvas_cache_invalidate(a)
    checksum:=f32(0)
    for &n in g.nodes {
        if canvas_node_visible(a,g,&n) { checksum+=node_rect(a,g,&n).height }
        for socket in n.inputs { if node_input_linked(g,&n,socket.id,a) { checksum+=1 } }
        for socket in n.outputs { checksum+=socket_position(a,g,&n,socket.id,true).y }
    }
    for link in g.links {
        from,to:=canvas_node_by_id(a,g,link.from_node),canvas_node_by_id(a,g,link.to_node)
        if from!=nil && to!=nil && !canvas_folded_link(a,g,link) {
            checksum+=socket_position(a,g,from,link.from_socket,true).y+socket_position(a,g,to,link.to_socket,false).y
        }
    }
    return checksum
}

@test
canvas_cache_large_procedure_avoids_repeated_graph_scans :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    g:=canvas_cache_test_fixture(384); a:=new(Editor)
    started:=time.tick_now(); original:=canvas_cache_test_workload(a,&g,false); original_time:=time.tick_since(started)
    started=time.tick_now(); cached:=canvas_cache_test_workload(a,&g,true); cached_time:=time.tick_since(started)
    testing.expect(t,original==cached)
    testing.expectf(t,cached_time<500*time.Millisecond,"Index and query %d nodes/%d links within a frame budget margin",len(g.nodes),len(g.links))
    testing.expectf(t,cached_time*4<original_time,"Indexed canvas queries stay at least four times faster than repeated scans")
    fmt.printf("Canvas queries (%d nodes/%d links): repeated scans %.3f ms, indexed %.3f ms\n",len(g.nodes),len(g.links),time.duration_seconds(original_time)*1000,time.duration_seconds(cached_time)*1000)
}
