package acceptance

import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"

PARAMETER_PROJECTION_SOURCE :: `package parameter_projection

observe :: proc(value: int) {}

blend_pair :: proc(first, second: int) -> (int, int) {
    return first + second, first - second
}

near_and_far :: proc(value: int) -> int {
    observe(value)
    observe(0)
    observe(1)
    observe(2)
    observe(3)
    observe(4)
    observe(5)
    observe(6)
    observe(7)
    observe(value)
    return value
}

local_shadow :: proc(value: int) -> int {
    if true {
        value := value + 1
        observe(value)
    }
    return value
}

named_result :: proc(value: int) -> (total: int) {
    total = value + 1
    return
}

separate_loop :: proc(limit: int) -> int {
    total := 0
    for index in 0..<2 {
        total += limit
    }
    return total
}
`

parameter_projection_catalog :: proc(t:^testing.T) -> e.Catalog {
    root:=test_root(t,"parameter-projection")
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),PARAMETER_PROJECTION_SOURCE)==nil)
    return e.build_catalog(root,&e.Config{})
}

@test
parameter_projection_near_math_uses_inputs_directly_and_keeps_stable_ids :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=parameter_projection_catalog(t); procedure:=dataflow_fixture_entry(&catalog,"blend_pair")
    testing.expect(t,procedure!=nil); if procedure==nil { return }
    g:=e.body_projection(procedure,&catalog)
    entry:=e.node_by_id(&g,e.scope_by_id(&g,g.root_scope).entry)
    first,second:=dataflow_value_socket(entry,true,"int","first"),dataflow_value_socket(entry,true,"int","second")
    testing.expect(t,first!=nil && second!=nil); if first==nil || second==nil { return }
    operators,returns:=0,0
    for &node in g.nodes {
        testing.expect(t,node.kind!=.Read,"Nearby formal inputs do not acquire redundant Read cards")
        if node.kind==.Operator {
            operators+=1
            a,b:=dataflow_value_socket(&node,false,"int","a"),dataflow_value_socket(&node,false,"int","b")
            testing.expect(t,dataflow_link(&g,entry.id,first,node.id,a) && dataflow_link(&g,entry.id,second,node.id,b),"Both operands use the correctly named Inputs outputs")
        }
        if node.kind==.Return { returns+=1 }
    }
    testing.expect(t,operators==2 && returns==1 && len(g.nodes)==4,"The two-result function contains only Inputs, Add, Subtract, and Return")
    for scope in g.scopes { horizontal_test_scope(t,&g,scope.id) }
    repeat:=e.body_projection(procedure,&catalog)
    testing.expect(t,len(g.nodes)==len(repeat.nodes) && len(g.links)==len(repeat.links))
    for node,index in g.nodes {
        if index<len(repeat.nodes) { other:=repeat.nodes[index]; testing.expect(t,node.id==other.id && node.kind==other.kind && node.position==other.position,"Refresh preserves source IDs and deterministic compact layout") }
    }
    for link,index in g.links { if index<len(repeat.links) { testing.expect(t,link==repeat.links[index],"Refresh preserves link IDs and exact parameter socket routing") } }
}

@test
parameter_projection_near_and_far_uses_are_independent :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=parameter_projection_catalog(t); procedure:=dataflow_fixture_entry(&catalog,"near_and_far")
    testing.expect(t,procedure!=nil); if procedure==nil { return }
    g:=e.body_projection(procedure,&catalog); entry:=e.node_by_id(&g,e.scope_by_id(&g,g.root_scope).entry)
    output:=dataflow_value_socket(entry,true,"int","value")
    calls:[dynamic]^e.Node; defer delete(calls)
    for &node in g.nodes { if node.kind==.Call && node.name=="observe" { append(&calls,&node) } }
    testing.expect(t,len(calls)==10); if len(calls)!=10 { return }
    testing.expect(t,dataflow_link(&g,entry.id,output,calls[0].id,dataflow_value_socket(calls[0],false,"int","value")),"The first use wires directly from Inputs")
    last:=calls[len(calls)-1]; input:=dataflow_value_socket(last,false,"int","value")
    testing.expect(t,input!=nil); if input==nil { return }
    link:=e.incoming(&g,last.id,input.id); testing.expect(t,link!=nil); if link==nil { return }
    read:=e.node_by_id(&g,link.from_node)
    testing.expect(t,read!=nil && read.kind==.Read && read.name=="value" && read.callee_id==entry.id,"The late use retains a local parameter Read")
    if read!=nil { testing.expect(t,read.position[0]>entry.position[0]+e.SOURCE_NODE_WIDTH && last.position[0]-read.position[0]<=e.SOURCE_NODE_WIDTH+80,"The distant Read remains beside its consumer") }
    reads:=0; for node in g.nodes { if node.kind==.Read && node.callee_id==entry.id && node.name=="value" { reads+=1 } }
    testing.expect(t,reads==2,"Only the late call and late return retain parameter Reads")
}

@test
parameter_projection_preserves_local_shadows_named_results_and_loop_captures :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=parameter_projection_catalog(t)
    shadow:=dataflow_fixture_entry(&catalog,"local_shadow"); testing.expect(t,shadow!=nil); if shadow==nil { return }
    g:=e.body_projection(shadow,&catalog); entry:=e.scope_by_id(&g,g.root_scope).entry
    declaration:=dataflow_node(&g,.Variable,"value"); testing.expect(t,declaration!=nil)
    if declaration!=nil {
        local_reads:=0
        for node in g.nodes { if node.kind==.Read && node.name=="value" && node.callee_id==declaration.id { local_reads+=1; testing.expect(t,node.scope==declaration.scope,"A shadowed local Read retains its lexical binding") } }
        testing.expect(t,local_reads==1,"The mutable local remains a Read even near its consumers")
        initial:=store_test_input(&g,declaration.id); testing.expect(t,initial!=nil)
        if initial!=nil {
            initializer:=e.incoming(&g,declaration.id,initial.id); testing.expect(t,initializer!=nil)
            if initializer!=nil {
                expression:=e.node_by_id(&g,initializer.from_node); parameter_seen:=false
                if expression!=nil { for input in expression.inputs { if input.kind!=.Value { continue }; if operand:=e.incoming(&g,expression.id,input.id); operand!=nil { source:=e.node_by_id(&g,operand.from_node); parameter_seen=parameter_seen || source!=nil && (source.id==entry || source.kind==.Read && source.callee_id==entry) } } }
                testing.expect(t,parameter_seen,"A shadow initializer still reads the enclosing parameter")
            }
        }
    }
    named:=dataflow_fixture_entry(&catalog,"named_result"); testing.expect(t,named!=nil); if named!=nil {
        g=e.body_projection(named,&catalog); result_read:=dataflow_node(&g,.Read,"total")
        testing.expect(t,result_read!=nil && result_read.operation=="Named result reference","A named result keeps its mutable local Read and does not become an Inputs wire")
        parameter_reads:=0; for node in g.nodes { if node.kind==.Read && node.name=="value" { parameter_reads+=1 } }
        testing.expect(t,parameter_reads==0,"The nearby actual parameter still uses a direct Inputs wire")
    }
    loop:=dataflow_fixture_entry(&catalog,"separate_loop"); testing.expect(t,loop!=nil); if loop!=nil {
        g=e.body_projection(loop,&catalog); read:=dataflow_node(&g,.Read,"limit")
        testing.expect(t,read!=nil && read.scope!=g.root_scope && read.callee_id==e.scope_by_id(&g,g.root_scope).entry,"A separate loop canvas retains its parameter Read")
    }
}

@test
parameter_projection_shared_read_keeps_distant_and_vertical_consumers :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"shared_parameter",".","main"); g:=e.graph_by_id(&p,gid)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="value",type_name="int"}); e.sync_signature(&p,gid)
    entry:=e.node_by_id(g,e.scope_by_id(g,g.root_scope).entry); entry.position={0,0}
    params:=[]e.Parameter{{name="value",type_name="int"}}
    nearby:=e.create_call(&p,g,g.root_scope,{480,0},0,"observe",params,nil)
    distant:=e.create_call(&p,g,g.root_scope,{1280,0},0,"observe",params,nil)
    below:=e.create_call(&p,g,g.root_scope,{480,900},0,"observe",params,nil)
    read:=e.create_node(&p,g,.Read,g.root_scope,{960,400},"int")
    node:=e.node_by_id(g,read); node.name="value"; node.callee_id=entry.id
    for consumer in ([]e.Id{nearby,distant,below}) { testing.expect(t,e.connect_value(&p,g,read,0,consumer,0)=="") }
    original_links:=make([]e.Link,len(g.links)); copy(original_links,g.links[:])
    g.read_only=true
    testing.expect(t,e.project_near_parameter_inputs(g))
    source:=dataflow_value_socket(entry,true,"int","value")
    testing.expect(t,dataflow_link(g,entry.id,source,nearby,dataflow_value_socket(e.node_by_id(g,nearby),false,"int","value")),"The nearby consumer becomes a direct Inputs wire")
    testing.expect(t,e.node_by_id(g,read)!=nil,"A shared Read survives when any use remains distant")
    for consumer in ([]e.Id{distant,below}) {
        input:=dataflow_value_socket(e.node_by_id(g,consumer),false,"int","value"); link:=e.incoming(g,consumer,input.id)
        testing.expect(t,link!=nil && link.from_node==read,"Horizontally or vertically distant consumers retain their local Read")
    }
    for link,index in g.links { testing.expect(t,link.id==original_links[index].id && link.to_node==original_links[index].to_node && link.to_socket==original_links[index].to_socket,"Rewiring preserves consumer sockets and existing link identities") }
}
