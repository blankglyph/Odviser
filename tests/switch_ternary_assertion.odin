package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

switch_test_node :: proc(g:^e.Graph,kind:e.Node_Kind,value:string,scope:e.Id) -> ^e.Node {
    for &n in g.nodes { if n.kind==kind && n.value==value && n.scope==scope { return &n } }; return nil
}

switch_test_route :: proc(g:^e.Graph,n:^e.Node,output:string) -> ^e.Node {
    if n==nil { return nil }
    for socket in n.outputs { if socket.kind==.Execution && socket.name==output {
        for link in g.links { if link.from_node==n.id && link.from_socket==socket.id { return e.node_by_id(g,link.to_node) } }
    } }; return nil
}

@test
switch_selects_in_order_and_transfers_to_the_correct_body :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/switch_ternary_assertion"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&c,"ordinary"),&c)
    loop:=dataflow_node(&g,.While,"For / While"); testing.expect(t,loop!=nil); if loop==nil { return }
    sw:=dataflow_node(&g,.Switch,"Switch",loop.body_scope); testing.expect(t,sw!=nil); if sw==nil { return }
    d:=sw.body_scope
    first:=switch_test_node(&g,.Call,"choose(1)",d); second:=switch_test_node(&g,.Call,"choose(2)",d)
    first_test:=switch_test_node(&g,.CaseMatch,"choose(1)",d); second_test:=switch_test_node(&g,.CaseMatch,"choose(2)",d)
    grouped:=dataflow_node(&g,.SwitchCase,"Case choose(1), choose(2)",d)
    testing.expect(t,first!=nil && second!=nil && first_test!=nil && second_test!=nil && grouped!=nil)
    if first==nil || second==nil || first_test==nil || second_test==nil || grouped==nil { return }
    testing.expect(t,e.scope_exec_start(&g,d)==first.id && e.execution_next(&g,first.id)==first_test.id)
    testing.expect(t,switch_test_route(&g,first_test,"no match")==second && e.execution_next(&g,second.id)==second_test.id)
    testing.expect(t,switch_test_route(&g,first_test,"match")==grouped && switch_test_route(&g,second_test,"match")==grouped)
    last:=switch_test_node(&g,.CaseMatch,"8",d); fallback:=dataflow_node(&g,.SwitchCase,"Default",d)
    testing.expect(t,fallback!=nil && switch_test_route(&g,last,"no match")==fallback)
    testing.expect(t,fallback!=nil && len(sw.outputs)==5 && switch_test_route(&g,sw,"Default")==switch_test_node(&g,.Call,"note(\"default\")",fallback.body_scope))
    testing.expect(t,switch_test_route(&g,sw,"Case choose(1), choose(2)")==dataflow_node(&g,.Defer,"Defer",grouped.body_scope))
    next_arm:=dataflow_node(&g,.SwitchCase,"Case 3..<6",d); jump:=dataflow_node(&g,.Fallthrough,"Fallthrough",grouped.body_scope)
    testing.expect(t,jump!=nil && next_arm!=nil && jump.next_case==next_arm.id && len(jump.outputs)==0)
    for name in ([]string{"Break cases","Break"}) {
        found:=false
        for n in g.nodes { if n.kind==.Break && n.name==name && n.break_target==sw.id { found=true } }
        testing.expectf(t,found,"%s exits the switch",name)
    }
    restart:=dataflow_node(&g,.Continue,"Continue outer"); testing.expect(t,restart!=nil && restart.continue_loop==loop.id)
    cond_switch:=dataflow_node(&g,.Switch,"Switch",g.root_scope); testing.expect(t,cond_switch!=nil); if cond_switch==nil { return }
    condition:=dataflow_node(&g,.CaseMatch,"Test condition",cond_switch.body_scope)
    testing.expect(t,condition!=nil && dataflow_value_socket(condition,false,"bool","case")!=nil)
    miss:=switch_test_route(&g,condition,"no match"); testing.expect(t,miss!=nil && miss.name=="No match")
}

@test
type_switch_binds_the_narrowed_value_only_inside_its_case :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/switch_ternary_assertion"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&c,"types"),&c)
    sw:=dataflow_node(&g,.TypeSwitch,"Type Switch"); testing.expect(t,sw!=nil); if sw==nil { return }
    for item in ([][2]string{{"Case int","int"},{"Case string, bool","Variant"},{"Default","Variant"}}) {
        arm:=dataflow_node(&g,.SwitchCase,item[0],sw.body_scope); testing.expect(t,arm!=nil); if arm==nil { continue }
        entry:=e.node_by_id(&g,e.scope_by_id(&g,arm.body_scope).entry)
        testing.expect(t,dataflow_value_socket(entry,true,item[1],"item")!=nil)
        start:=switch_test_route(&g,sw,item[0])
        testing.expect(t,start!=nil && start.scope==arm.body_scope && start.kind!=.Entry && e.flow_scope_visible(&g,start.scope,g.root_scope))
        read:=dataflow_node(&g,.Read,"item",arm.body_scope)
        testing.expect(t,read!=nil && read.callee_id==entry.id && read.type_name==item[1])
    }
    cases:=0; for n in g.nodes { if n.kind==.CaseMatch && n.scope==sw.body_scope {
        cases+=1; testing.expect(t,n.inputs[2].has_default && n.inputs[2].type_name=="typeid")
    } }; testing.expect(t,cases==3)
}

@test
switch_case_wires_share_the_enclosing_continuation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/switch_ternary_assertion"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&c,"nested_routes"),&c)
    outer:=dataflow_node(&g,.Branch,"If / Else",g.root_scope)
    after:=switch_test_node(&g,.Call,"note(\"after\")",g.root_scope)
    testing.expect(t,outer!=nil && after!=nil); if outer==nil || after==nil { return }
    sw:=switch_test_route(&g,outer,"True")
    testing.expect(t,sw!=nil && sw.kind==.Switch); if sw==nil || sw.kind!=.Switch { return }
    testing.expect(t,len(sw.outputs)==5 && sw.join_node==after.id && outer.join_node==after.id)
    testing.expect(t,!e.flow_scope_visible(&g,sw.body_scope,g.root_scope))
    grouped:=switch_test_route(&g,sw,"Case 1, 2")
    probe:=switch_test_route(&g,sw,"Case 5")
    stop:=switch_test_route(&g,sw,"Case 4")
    testing.expect(t,grouped!=nil && probe!=nil && stop!=nil); if grouped==nil || probe==nil || stop==nil { return }
    testing.expect(t,grouped.value=="note(\"group\")" && e.execution_next(&g,grouped.id)==after.id)
    testing.expect(t,switch_test_route(&g,sw,"Case 3")==after && switch_test_route(&g,sw,"No match")==after)
    testing.expect(t,stop.kind==.Return && e.execution_next(&g,stop.id)==0)
    inner:=e.node_by_id(&g,e.execution_next(&g,probe.id))
    testing.expect(t,probe.name=="probe" && inner!=nil && inner.kind==.Branch && inner.join_node==after.id)
    inner_call:=switch_test_route(&g,inner,"True")
    testing.expect(t,inner_call!=nil && e.execution_next(&g,inner_call.id)==after.id)
    testing.expect(t,e.flow_scope_visible(&g,grouped.scope,g.root_scope) && e.hidden_scope_entry(&g,e.node_by_id(&g,e.scope_by_id(&g,grouped.scope).entry)))
    testing.expect(t,grouped.position[0]>sw.position[0] && after.position[0]>grouped.position[0])
    sw.collapsed=true
    testing.expect(t,!e.flow_scope_visible(&g,grouped.scope,g.root_scope) && e.flow_scope_visible(&g,after.scope,g.root_scope))
}

@test
ternary_arms_are_lazy_and_assertions_obey_optional_ok_arity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/switch_ternary_assertion"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&c,"choices"),&c)
    pick:=operator_store_input(&g,"picked"); testing.expect(t,pick!=nil && pick.kind==.Ternary); if pick==nil { return }
    cond:=dataflow_node(&g,.Call,"probe",g.root_scope)
    testing.expect(t,cond!=nil && e.execution_next(&g,cond.id)==pick.id && pick.type_name=="i32")
    for arm,i in ([2]e.Id{pick.body_scope,pick.else_scope}) {
        name:="left" if i==0 else "right"; call:=dataflow_node(&g,.Call,name,arm)
        testing.expect(t,call!=nil && e.scope_exec_start(&g,arm)==call.id)
    }
    nested:=operator_store_input(&g,"nested"); testing.expect(t,nested!=nil && nested.type_name=="i32")
    if nested!=nil { testing.expect(t,dataflow_node(&g,.Ternary,"Ternary If",nested.else_scope)!=nil) }
    state:=operator_store_input(&g,"state"); testing.expect(t,state!=nil && state.type_name=="State")
    if state!=nil {
        ready:=dataflow_node(&g,.ImplicitSelector,".Ready",state.body_scope); testing.expect(t,ready!=nil && ready.type_name=="State")
    }
    for item in ([][2]string{{"checked","int"},{"separate","int"},{"inferred","int"},{"hinted","bool"}}) {
        a:=operator_store_input(&g,item[0]); testing.expect(t,a!=nil && a.kind==.TypeAssertion && a.type_name==item[1] && len(a.outputs)==2)
    }
    value:=operator_store_input(&g,"got"); ok_store:=dataflow_node(&g,.Variable,"ok")
    testing.expect(t,value!=nil && ok_store!=nil && ok_store.type_name=="bool")
    if value!=nil && ok_store!=nil {
        testing.expect(t,dataflow_link(&g,value.id,dataflow_value_socket(value,true,"bool","ok"),ok_store.id,dataflow_value_socket(ok_store,false,"bool")))
    }
    fallback:=dataflow_node(&g,.OrElse,"or_else")
    testing.expect(t,fallback!=nil && dataflow_node(&g,.Ternary,"Ternary If",fallback.body_scope)!=nil)
    g=e.body_projection(dataflow_fixture_entry(&c,"pair"),&c)
    ret:=dataflow_node(&g,.Return,"Return"); a:=dataflow_node(&g,.TypeAssertion,"Type Assertion")
    testing.expect(t,ret!=nil && a!=nil && dataflow_link(&g,a.id,dataflow_value_socket(a,true,"bool","ok"),ret.id,dataflow_value_socket(ret,false,"bool")))
}
