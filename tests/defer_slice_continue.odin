package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
defer_actions_and_continue_targets_follow_their_lexical_blocks :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/defer_slice_continue"),&e.Config{target="windows_amd64"})
    entry:=dataflow_fixture_entry(&c,"control"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&c)
    outer:=dataflow_node(&g,.While,"For / While"); inner:=dataflow_node(&g,.Range,"Range")
    testing.expect(t,outer!=nil && inner!=nil); if outer==nil || inner==nil { return }
    post:=e.node_by_id(&g,outer.loop_post)
    testing.expect(t,post!=nil && post.kind==.Call && post.name=="step" && post.scope==outer.body_scope)
    update:=switch_test_route(&g,post,"then")
    testing.expect(t,update!=nil && update.kind==.Assign && switch_test_route(&g,update,"then")==outer)
    local:=dataflow_node(&g,.Variable,"i")
    defers:[dynamic]^e.Node
    continues:=0
    for &n in g.nodes {
        testing.expect(t,n.kind!=.Source)
        #partial switch n.kind {
        case .Defer:
            append(&defers,&n)
            cleanup:=dataflow_node(&g,.Call,"observe",n.body_scope)
            testing.expect(t,cleanup!=nil && n.body_scope!=0 && n.body_scope!=n.scope)
            testing.expect(t,len(n.inputs)==1 && len(n.outputs)==1 && n.outputs[0].kind==.Execution)
        case .Continue:
            continues+=1
            testing.expect(t,len(n.inputs)==1 && len(n.outputs)==1 && e.execution_next(&g,n.id)==0)
            target:=outer if n.name=="Continue outer" else inner
            testing.expect(t,n.continue_loop==target.id)
            resume:=post if target==outer else inner
            testing.expect(t,switch_test_route(&g,&n,"Next")==resume)
            arm:=e.scope_by_id(&g,n.scope); branch:=e.node_by_id(&g,arm.owner)
            testing.expect(t,branch!=nil && e.branch_arm_start(&g,branch,0)==n.id && branch.join_node!=0)
        }
    }
    testing.expect(t,continues==2 && len(defers)==4); if len(defers)!=4 { return }
    testing.expect(t,defers[0].previous_defer==0 && defers[1].previous_defer==0)
    testing.expect(t,defers[2].previous_defer==defers[0].id && defers[3].previous_defer==0)
    testing.expect(t,e.execution_next(&g,defers[0].id)==defers[1].id && e.execution_next(&g,defers[1].id)==defers[2].id)
    step:=dataflow_node(&g,.Call,"step",defers[0].body_scope)
    cleanup:=dataflow_node(&g,.Call,"observe",defers[0].body_scope)
    testing.expect(t,step!=nil && cleanup!=nil && e.execution_next(&g,step.id)==cleanup.id)
    read:=dataflow_node(&g,.Read,"i",defers[3].body_scope)
    testing.expect(t,local!=nil && read!=nil && read.callee_id==local.id)
}

@test
loop_body_exit_and_backward_wires_have_distinct_targets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/defer_slice_continue"),&e.Config{})
    g:=e.body_projection(dataflow_fixture_entry(&c,"repeat_and_exit"),&c)
    outer:=switch_test_node(&g,.Call,"keep_going()",g.root_scope)
    testing.expect(t,outer==nil) // The condition call belongs to each iteration.
    loop:=dataflow_node(&g,.While,"For / While",g.root_scope)
    testing.expect(t,loop!=nil); if loop==nil { return }
    condition:=dataflow_node(&g,.Call,"keep_going",loop.branch_arms[0].condition_scope)
    inner:=switch_test_route(&g,loop,"Body")
    bare:=switch_test_route(&g,loop,"Exit")
    testing.expect(t,condition!=nil && inner!=nil && bare!=nil); if inner==nil || bare==nil { return }
    testing.expect(t,inner.kind==.Range && bare.kind==.While && switch_test_route(&g,inner,"Exit")==loop)
    stop:=switch_test_route(&g,bare,"Body")
    testing.expect(t,stop!=nil && stop.kind==.Break && len(bare.outputs)==1)
    empty:=switch_test_route(&g,stop,"Exit")
    testing.expect(t,empty!=nil && empty.kind==.Range); if empty==nil { return }
    end:=switch_test_route(&g,empty,"Exit")
    testing.expect(t,switch_test_route(&g,empty,"Body")==empty && end!=nil && end.name=="Procedure exit")
    work:=dataflow_node(&g,.Call,"observe",inner.body_scope)
    branch:=switch_test_route(&g,inner,"Body")
    jump:=switch_test_route(&g,branch,"True")
    testing.expect(t,work!=nil && jump!=nil && jump.break_target==inner.id && switch_test_route(&g,jump,"Exit")==loop)
    for link in g.links {
        from,to:=e.node_by_id(&g,link.from_node),e.node_by_id(&g,link.to_node)
        out:=e.socket_by_id(from,link.from_socket,true); input:=e.socket_by_id(to,link.to_socket,false)
        testing.expect(t,out!=nil && input!=nil); if input==nil { continue }
        testing.expect(t,link.loop_back==(input.name=="Repeat" && input.kind==.Execution))
    }
    testing.expect(t,work!=nil && switch_test_route(&g,work,"then")==inner && e.flow_scope_visible(&g,work.scope,g.root_scope))
    loop.collapsed=true
    testing.expect(t,work!=nil && !e.flow_scope_visible(&g,work.scope,g.root_scope) && e.flow_scope_visible(&g,bare.scope,g.root_scope))
}

@test
slice_bounds_keep_their_source_order_and_result_types :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/defer_slice_continue"),&e.Config{target="windows_amd64"})
    entry:=dataflow_fixture_entry(&c,"slices"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&c)
    cases:=[]struct{name,result:string,low,high:bool}{
        {"whole","[]int",false,false},{"prefix","string",false,true},{"suffix","[^]u8",true,false},
        {"bounded","[]u8",true,true},{"named_view","Bytes",false,false},{"array_view","[]u8",false,false},
        {"limited_view","[]u8",false,false},{"soa_view","#soa[]Point",false,false},
        {"dynamic_view","[]int",false,false},{"computed","[]int",true,true},{"unknown","?",false,false},
    }
    for item in cases {
        n:=operator_store_input(&g,item.name)
        testing.expectf(t,n!=nil && n.kind==.Slice,"%s receives a Slice",item.name); if n==nil || n.kind!=.Slice { continue }
        testing.expectf(t,len(n.outputs)==1 && n.outputs[0].type_name==item.result,"%s result is %s, got %s",item.name,item.result,n.type_name)
        testing.expect(t,len(n.inputs)==3 && e.incoming(&g,n.id,n.inputs[0].id)!=nil)
        testing.expect(t,(e.incoming(&g,n.id,n.inputs[1].id)!=nil)==item.low)
        testing.expect(t,(e.incoming(&g,n.id,n.inputs[2].id)!=nil)==item.high)
        if !item.low { testing.expect(t,n.inputs[1].name=="low (0)") }
        if !item.high { testing.expect(t,n.inputs[2].name=="high (omitted)") }
        if item.name=="computed" {
            names:=[3]string{"values","low_bound","high_bound"}
            previous:e.Id
            for socket,i in n.inputs {
                link:=e.incoming(&g,n.id,socket.id); testing.expect(t,link!=nil); if link==nil { continue }
                call:=e.node_by_id(&g,link.from_node)
                testing.expect(t,call.kind==.Call && call.name==names[i])
                if previous!=0 { testing.expect(t,e.execution_next(&g,previous)==call.id) }; previous=call.id
            }
        }
    }
}
