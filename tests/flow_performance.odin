package acceptance

import "core:mem"
import "core:testing"
import "core:time"
import e "../src/engine"

// Each statement has three expression helpers and an immediate result Store.
// This exercises the helper-placement and folding paths that dominate a large
// source procedure, without timing parsing, file I/O, or fixture construction.
flow_performance_statements :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,scope:e.Id,count:int) -> e.Id {
    previous:=e.scope_by_id(g,scope).entry
    seed:=e.create_node(p,g,.Declare,scope,{})
    e.node_by_id(g,seed).name="seed"
    testing.expect(t,e.connect_exec(p,g,previous,seed)=="")
    previous=seed
    argument:=[]e.Parameter{{name="argument",type_name="i32"}}
    result:=[]e.Parameter{{name="result",type_name="i32"}}
    for _ in 0..<count {
        read:=e.create_node(p,g,.Read,scope,{})
        e.node_by_id(g,read).callee_id=seed
        value:=lit(p,g,scope,"1")
        sum:=e.create_node(p,g,.Add,scope,{})
        call:=e.create_call(p,g,scope,{},0,"phase",argument,result)
        store:=e.create_node(p,g,.Variable,scope,{})
        testing.expect(t,e.connect_value(p,g,read,0,sum,0)=="")
        testing.expect(t,e.connect_value(p,g,value,0,sum,1)=="")
        testing.expect(t,e.connect_value(p,g,sum,0,call,0)=="")
        testing.expect(t,e.connect_value(p,g,call,0,store,0)=="")
        testing.expect(t,e.connect_exec(p,g,previous,call)=="")
        testing.expect(t,e.connect_exec(p,g,call,store)=="")
        previous=store
    }
    return previous
}

flow_performance_branch_tree :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,scope,previous:e.Id,depth:int) {
    branch:=e.create_node(p,g,.Branch,scope,{})
    testing.expect(t,e.connect_exec(p,g,previous,branch)=="")
    // Copy the scope identities before appending nodes can reallocate the slice.
    arms:=[2]e.Id{e.node_by_id(g,branch).body_scope,e.node_by_id(g,branch).else_scope}
    for arm,index in arms {
        last:=flow_performance_statements(t,p,g,arm,6)
        if index==0 && depth>1 { flow_performance_branch_tree(t,p,g,arm,last,depth-1) }
    }
    continuation:=e.create_call(p,g,scope,{},0,"continue",nil,nil)
    testing.expect(t,e.connect_exec(p,g,branch,continuation)=="")
}

Flow_Performance_Card :: struct { id:e.Id,position,size:e.Vec2 }

flow_performance_check_geometry :: proc(t:^testing.T,g:^e.Graph) {
    cards:[dynamic]Flow_Performance_Card
    for &node in g.nodes {
        if owner:=e.folded_store_owner(g,node.id); owner!=0 {
            testing.expectf(t,node.position==e.node_by_id(g,owner).position,"Folded Store %d follows its Call's position",node.id)
        }
        if node.kind==.Frame || !e.flow_node_visible(g,&node) || !e.flow_scope_visible(g,node.scope,g.root_scope) { continue }
        append(&cards,Flow_Performance_Card{node.id,node.position,{e.flow_node_width(g,&node),e.flow_display_node_height(g,&node)}})
    }
    // Cache card dimensions before comparing pairs so verification itself does
    // not repeat folding/visibility work inside the large fixture's pair loop.
    for a,i in cards {
        for b,j in cards {
            if j<=i { continue }
            separated:=a.position[0]+a.size[0]<=b.position[0] || b.position[0]+b.size[0]<=a.position[0] || a.position[1]+a.size[1]<=b.position[1] || b.position[1]+b.size[1]<=a.position[1]
            testing.expectf(t,separated,"Visible cards %d and %d retain separate lanes",a.id,b.id)
        }
    }
    for link in g.links {
        if link.broken { continue }
        from:=e.node_by_id(g,e.flow_layout_node_id(g,link.from_node))
        to:=e.node_by_id(g,e.flow_layout_node_id(g,link.to_node))
        if from==nil || to==nil || from.id==to.id || from.scope!=to.scope { continue }
        testing.expectf(t,from.position[0]+e.flow_node_width(g,from)<=to.position[0],"Layout flows from %d to %d",from.id,to.id)
        if !e.flow_layout_execution_node(from) {
            testing.expectf(t,to.position[0]-from.position[0]<=e.flow_layout_width(g)+80.01,"Helper %d stays beside its consumer %d",from.id,to.id)
        }
    }
}

flow_performance_check_arrangement :: proc(t:^testing.T,g:^e.Graph) {
    expected:=make(map[e.Id]e.Vec2)
    for pass in 0..<3 {
        if pass==1 {
            for i in 0..<len(g.nodes)/2 { j:=len(g.nodes)-1-i; g.nodes[i],g.nodes[j]=g.nodes[j],g.nodes[i] }
            for i in 0..<len(g.links)/2 { j:=len(g.links)-1-i; g.links[i],g.links[j]=g.links[j],g.links[i] }
            for i in 0..<len(g.scopes)/2 { j:=len(g.scopes)-1-i; g.scopes[i],g.scopes[j]=g.scopes[j],g.scopes[i] }
            for &node in g.nodes { node.position={1234,-999} }
        }
        started:=time.tick_now()
        e.layout_graph_left_to_right(g,e.flow_layout_width(g))
        elapsed:=time.tick_since(started)
        // The repaired layout completes far below this ceiling. Allow seconds
        // for slower/debug CI hosts while catching the previous multi-second
        // helper-by-helper, link-by-link repeated traversal regression.
        testing.expectf(t,elapsed<3*time.Second,"Arrange %d nodes/%d links/%d scopes in under 3 seconds (pass %d took %.3f s)",len(g.nodes),len(g.links),len(g.scopes),pass,time.duration_seconds(elapsed))
        if pass==0 {
            for node in g.nodes { expected[node.id]=node.position }
            flow_performance_check_geometry(t,g)
        } else {
            for node in g.nodes { testing.expectf(t,node.position==expected[node.id],"Node %d keeps its position after reordered and repeated layouts",node.id) }
        }
    }
}

@test
flow_layout_large_expression_and_folded_store_spine_remains_responsive :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"large_main",".","main"); g:=e.graph_by_id(&p,gid)
    last:=flow_performance_statements(t,&p,g,g.root_scope,96)
    returned:=e.create_node(&p,g,.Return,g.root_scope,{})
    testing.expect(t,e.connect_exec(&p,g,last,returned)=="")
    flow_performance_check_arrangement(t,g)
}

@test
flow_layout_nested_branch_forest_is_fast_and_independent_of_scope_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"nested_main",".","main"); g:=e.graph_by_id(&p,gid)
    flow_performance_branch_tree(t,&p,g,g.root_scope,e.scope_by_id(g,g.root_scope).entry,5)
    flow_performance_check_arrangement(t,g)
}
