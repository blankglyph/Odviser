package acceptance

import "core:testing"
import "core:mem"
import e "../src/engine"

horizontal_test_height :: proc(g:^e.Graph,node:^e.Node) -> f32 { return e.flow_display_node_height(g,node) }

horizontal_test_scope :: proc(t:^testing.T,g:^e.Graph,scope:e.Id) {
    entry:=e.node_by_id(g,e.scope_by_id(g,scope).entry)
    testing.expect(t,entry!=nil,"Each scope has an input entry")
    for &node in g.nodes {
        if node.scope!=scope || node.kind==.Frame || !e.flow_node_visible(g,&node) { continue }
        if entry!=nil && e.flow_node_visible(g,entry) && node.id!=entry.id { testing.expectf(t,entry.position[0]<node.position[0],"%s scope input entry is left of %s",g.name,node.name) }
        if node.kind==.Return {
            for &other in g.nodes { if other.scope==scope && other.kind!=.Return && other.kind!=.Frame && e.flow_node_visible(g,&other) {
                testing.expectf(t,node.position[0]>other.position[0],"%s scope Return is right of %s",g.name,other.name)
            } }
        }
    }
    for link in g.links {
        if link.broken { continue }
        from,to:=e.node_by_id(g,e.flow_layout_node_id(g,link.from_node)),e.node_by_id(g,e.flow_layout_node_id(g,link.to_node))
        if from!=nil && to!=nil && from.id==to.id { continue }
        if from==nil || to==nil || from.scope!=scope || to.scope!=scope { continue }
        testing.expectf(t,from.position[0]+e.flow_node_width(g,from)<=to.position[0],"%s flows horizontally from %s to %s",g.name,from.name,to.name)
    }
    for &a,i in g.nodes {
        if a.scope!=scope || a.kind==.Frame || !e.flow_node_visible(g,&a) { continue }
        for &b,j in g.nodes {
            if j<=i || b.scope!=scope || b.kind==.Frame || !e.flow_node_visible(g,&b) { continue }
            separated:=a.position[0]+e.flow_node_width(g,&a)<=b.position[0] || b.position[0]+e.flow_node_width(g,&b)<=a.position[0] || a.position[1]+horizontal_test_height(g,&a)<=b.position[1] || b.position[1]+horizontal_test_height(g,&b)<=a.position[1]
            testing.expectf(t,separated,"Rendered %s and %s do not overlap in %s",a.name,b.name,g.name)
        }
    }
}

@test
source_procedure_layout_flows_left_to_right_in_every_nested_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog()
    for name in ([]string{"main","first_nonempty_path","resolve","type_edges"}) {
        entry:=dataflow_fixture_entry(&c,name); testing.expectf(t,entry!=nil,"%s is indexed",name); if entry==nil { continue }
        g:=e.body_projection(entry,&c)
        for scope in g.scopes { horizontal_test_scope(t,&g,scope.id) }
        for &node in g.nodes {
            if node.kind!=.Read { continue }
            for link in g.links {
                if link.broken || link.from_node!=node.id { continue }
                consumer:=e.node_by_id(&g,link.to_node); if consumer==nil || consumer.scope!=node.scope { continue }
                testing.expectf(t,consumer.position[0]-node.position[0]<=e.flow_layout_width(&g)+80.01,"Local Read %s stays beside its consumer %s",node.name,consumer.name)
            }
        }
    }
}

@test
horizontal_layout_is_stable_after_node_and_link_reordering :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"main"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&c); expected:=make(map[e.Id]e.Vec2)
    for node in g.nodes { expected[node.id]=node.position }
    for i in 0..<len(g.nodes)/2 { j:=len(g.nodes)-1-i; g.nodes[i],g.nodes[j]=g.nodes[j],g.nodes[i] }
    for i in 0..<len(g.links)/2 { j:=len(g.links)-1-i; g.links[i],g.links[j]=g.links[j],g.links[i] }
    for &node in g.nodes { node.position={1234,-999} }
    e.layout_graph_left_to_right(&g)
    for node in g.nodes { testing.expectf(t,node.position==expected[node.id],"%s retains its deterministic location independently of slice order and previous position",node.name) }
}

@test
horizontal_layout_packs_local_reads_and_tall_argument_nodes_without_overlap :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"horizontal",".","main"); g:=e.graph_by_id(&p,gid)
    append(&g.results,e.Parameter{name="result",type_name="i32"}); e.sync_signature(&p,gid)
    entry:=e.scope_by_id(g,g.root_scope).entry; previous:=entry
    result:=[1]e.Parameter{{name="result",type_name="i32"}}
    for _ in 0..<4 {
        call:=e.create_call(&p,g,g.root_scope,{},0,"phase",nil,result[:]); testing.expect(t,e.connect_exec(&p,g,previous,call)==""); previous=call
    }
    parameters:[dynamic]e.Parameter
    for _ in 0..<12 { append(&parameters,e.Parameter{name="argument",type_name="i32"}) }
    tall:=e.create_call(&p,g,g.root_scope,{},0,"many_arguments",parameters[:],result[:])
    testing.expect(t,e.connect_exec(&p,g,previous,tall)=="")
    read:=e.create_node(&p,g,.Read,g.root_scope,{}); e.node_by_id(g,read).name="local"
    testing.expect(t,e.connect_value(&p,g,read,0,tall,0)=="")
    independent:[2]e.Id
    for i in 0..<2 {
        independent[i]=e.create_node(&p,g,.Add,g.root_scope,{})
        testing.expect(t,e.connect_value(&p,g,lit(&p,g,g.root_scope,"1"),0,independent[i],0)=="")
        testing.expect(t,e.connect_value(&p,g,lit(&p,g,g.root_scope,"2"),0,independent[i],1)=="")
        testing.expect(t,e.connect_value(&p,g,independent[i],0,tall,i+1)=="")
    }
    for i in 3..<12 { value:=lit(&p,g,g.root_scope,"1"); testing.expect(t,e.connect_value(&p,g,value,0,tall,i)=="") }
    returned:=e.create_node(&p,g,.Return,g.root_scope,{})
    testing.expect(t,e.connect_exec(&p,g,tall,returned)==""); testing.expect(t,e.connect_value(&p,g,tall,0,returned,0)=="")
    e.layout_scope_left_to_right(g,g.root_scope,e.flow_layout_width(g))
    horizontal_test_scope(t,g,g.root_scope)
    read_node,consumer,input:=e.node_by_id(g,read),e.node_by_id(g,tall),e.node_by_id(g,entry)
    testing.expect(t,consumer.position[0]-read_node.position[0]<=e.flow_layout_width(g)+80.01,"A later local Read occupies the column directly before its consumer")
    testing.expect(t,read_node.position[0]>input.position[0]+2*(e.flow_layout_width(g)+80),"Local Read does not collect in the leftmost input columns")
    testing.expect(t,horizontal_test_height(g,consumer)>300,"The fixture verifies vertical packing around a tall node")
    first,second:=e.node_by_id(g,independent[0]),e.node_by_id(g,independent[1])
    testing.expect(t,first.position[0]==second.position[0] && first.position[1]!=second.position[1],"Independent expression branches share a stage in separate vertical lanes")
}
