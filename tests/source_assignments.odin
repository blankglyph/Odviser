package acceptance

import "core:testing"
import "core:mem"
import e "../src/engine"

assignment_fixture_catalog :: proc() -> e.Catalog {
    return e.build_catalog(e.absolute_path("tests/fixtures/assignments"),&e.Config{target="windows_amd64"})
}

@test
source_uninitialized_initializers_supply_the_declared_type :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=assignment_fixture_catalog(); entry:=dataflow_fixture_entry(&catalog,"uninitialized_locals")
    testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog)
    for item in ([][2]string{{"scratch","[4]u8"},{"pending","i16"}}) {
        value:=operator_store_input(&g,item[0])
        testing.expect(t,value!=nil && value.kind==.Uninitialized); if value==nil { continue }
        testing.expect(t,value.value=="---" && value.type_name==item[1])
        testing.expect(t,value.source.file==entry.source.file && entry.file.src[value.source.offset:value.source.end_offset]=="---")
        testing.expect(t,len(value.inputs)==0 && len(value.outputs)==1 && dataflow_value_socket(value,true,item[1],"value")!=nil)
    }
    first:=e.node_by_id(&g,e.scope_exec_start(&g,g.root_scope))
    testing.expect(t,first!=nil && first.kind==.Variable && first.name=="scratch")
    ready:=operator_store_input(&g,"ready"); testing.expect(t,ready!=nil && ready.kind==.Literal && ready.value=="7")
    testing.expect(t,dataflow_node(&g,.Declare,"zeroed")!=nil)
    for n in g.nodes { testing.expect(t,n.kind!=.Source) }
}

@test
source_literal_assignments_are_ordered_execution_statements :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=assignment_fixture_catalog(); entry:=dataflow_fixture_entry(&catalog,"literal_assignments"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog); current:=e.scope_exec_start(&g,g.root_scope)
    for expected,i in ([]string{":=","=","+="}) {
        n:=e.node_by_id(&g,current); testing.expect(t,n!=nil && e.is_store_node(n),"A literal write occupies the execution chain"); if n==nil { return }
        testing.expect(t,n.name=="var1" && n.operation==expected,"Declaration, assignment and compound assignment retain their source operator")
        testing.expect(t,e.flow_node_visible(&g,n),"Literal writes are standalone visible cards")
        if i==2 { testing.expect(t,dataflow_value_socket(n,false,"int","previous")!=nil,"Compound assignment shows its old variable value") }
        current=e.execution_next(&g,current)
    }
    testing.expect(t,e.node_by_id(&g,current)!=nil && e.node_by_id(&g,current).kind==.Return,"Return follows all three ordered writes")
    horizontal_test_scope(t,&g,g.root_scope)
}

@test
source_parallel_assignments_share_atomic_group_and_preserve_read_bindings :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=assignment_fixture_catalog(); entry:=dataflow_fixture_entry(&catalog,"parallel_assignments"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog); call:=dataflow_node(&g,.Call,"pair"); a:=dataflow_node(&g,.Variable,"a"); b:=dataflow_node(&g,.Variable,"b")
    testing.expect(t,call!=nil && a!=nil && b!=nil); if call==nil || a==nil || b==nil { return }
    testing.expect(t,e.execution_next(&g,call.id)==a.id && e.execution_next(&g,a.id)==b.id,"Both result writes remain consecutive execution statements")
    testing.expect(t,a.assignment_group!=0 && a.assignment_group==b.assignment_group,"Multi-result declaration has one atomic assignment identity")
    left,right:=dataflow_node(&g,.Assign,"a"),dataflow_node(&g,.Assign,"b"); testing.expect(t,left!=nil && right!=nil); if left==nil || right==nil { return }
    testing.expect(t,left.assignment_group==right.assignment_group && left.assignment_group!=a.assignment_group,"Swap writes share their own atomic assignment identity")
    for node,i in ([]^e.Node{left,right}) {
        input:=dataflow_value_socket(node,false,"int","value"); testing.expect(t,input!=nil); if input==nil { continue }
        link:=e.incoming(&g,node.id,input.id); testing.expect(t,link!=nil); if link==nil { continue }
        read:=e.node_by_id(&g,link.from_node); expected:=i==0 ? b.id : a.id
        testing.expect(t,read!=nil && read.kind==.Read && read.callee_id==expected,"Swap RHS reads the original opposite binding")
    }
    testing.expect(t,e.folded_store_owner(&g,a.id)==call.id && e.folded_store_owner(&g,b.id)==call.id,"Direct multi-result stores share their call display")
    call.stores_expanded=true; e.layout_graph_left_to_right(&g)
    testing.expect(t,e.flow_node_visible(&g,a) && e.flow_node_visible(&g,b),"Expanding the call exposes both canonical Store cards")
    horizontal_test_scope(t,&g,g.root_scope)
}

@test
source_if_paths_reconverge_directly_on_one_continuation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=assignment_fixture_catalog(); entry:=dataflow_fixture_entry(&catalog,"branch_assignments"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog); branch:=dataflow_node(&g,.Branch,"If / Else"); call:=dataflow_node(&g,.Call,"consume_path"); store:=dataflow_node(&g,.Assign,"data_root")
    testing.expect(t,branch!=nil && call!=nil && store!=nil); if branch==nil || call==nil || store==nil { return }
    testing.expect(t,branch.join_node==call.id && e.execution_next(&g,store.id)==call.id,"The selected arm tail enters the shared next call")
    testing.expect(t,e.branch_arm_start(&g,branch,0)==store.id && e.branch_arm_start(&g,branch,1)==call.id,"True enters Store directly and empty Else enters Call directly")
    for socket in branch.outputs { testing.expect(t,socket.name!="then","If / Else has only conditional execution outputs") }
    for &node in g.nodes { if e.hidden_scope_entry(&g,&node) { testing.expect(t,!e.flow_node_visible(&g,&node),"Arm Entry identities are invisible lexical metadata") } }
    testing.expect(t,store.position[0]>branch.position[0] && call.position[0]>=store.position[0]+e.flow_node_width(&g,store),"Converged Call is to the right of branch work")
    for scope in g.scopes { horizontal_test_scope(t,&g,scope.id) }
}

@test
source_nested_and_terminal_branch_tails_keep_their_continuations :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=assignment_fixture_catalog()
    for name in ([]string{"nested_assignments","terminal_branch"}) {
        entry:=dataflow_fixture_entry(&catalog,name); testing.expect(t,entry!=nil); if entry==nil { continue }
        g:=e.body_projection(entry,&catalog); call:=dataflow_node(&g,.Call,"consume_number"); testing.expect(t,call!=nil); if call==nil { continue }
        for &node in g.nodes {
            if node.kind==.Assign { testing.expect(t,e.execution_next(&g,node.id)==call.id,"All continuing nested write tails reach the shared continuation") }
            if node.kind==.Return { testing.expect(t,e.execution_next(&g,node.id)==0,"Terminal returns never acquire continuation edges") }
        }
        for scope in g.scopes { horizontal_test_scope(t,&g,scope.id) }
    }
}
