package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
context_and_map_types_supply_typed_values :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/context_break_map"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"read_context"),&catalog)
    ctx:=operator_store_input(&g,"current")
    allocator:=operator_store_input(&g,"allocator")
    index:=operator_store_input(&g,"index")
    testing.expect(t,ctx!=nil && ctx.kind==.Context && ctx.value=="context" && ctx.outputs[0].type_name=="runtime.Context")
    testing.expect(t,allocator!=nil && allocator.kind==.Field && allocator.type_name=="runtime.Allocator")
    if allocator!=nil {
        link:=e.incoming(&g,allocator.id,allocator.inputs[0].id)
        testing.expect(t,link!=nil && e.node_by_id(&g,link.from_node).kind==.Context)
    }
    testing.expect(t,index!=nil && index.type_name=="int")
    assignment:=dataflow_node(&g,.Assign,"context.user_ptr")
    testing.expect(t,assignment!=nil && assignment.type_name=="rawptr")

    g=e.body_projection(dataflow_fixture_entry(&catalog,"map_types"),&catalog)
    for n in g.nodes { testing.expect(t,n.kind!=.Source) }
    outer:=operator_store_input(&g,"Type")
    testing.expect(t,outer!=nil && outer.kind==.MapType); if outer==nil || outer.kind!=.MapType { return }
    testing.expect(t,len(outer.inputs)==2 && len(outer.outputs)==1 && outer.outputs[0].type_name=="typeid")
    key:=e.incoming(&g,outer.id,outer.inputs[0].id)
    testing.expect(t,outer.inputs[0].name=="key type" && key!=nil && e.node_by_id(&g,key.from_node).kind==.ArrayType)
    link:=e.incoming(&g,outer.id,outer.inputs[1].id)
    testing.expect(t,link!=nil); if link!=nil {
        nested:=e.node_by_id(&g,link.from_node)
        testing.expect(t,nested.kind==.MapType && nested.inputs[0].default_value=="string" && nested.inputs[1].default_value=="^Item")
    }
    literal:=operator_store_input(&g,"value_type")
    testing.expect(t,literal!=nil && literal.kind==.MapType)
    if literal!=nil {
        element:=e.incoming(&g,literal.id,literal.inputs[1].id)
        testing.expect(t,element!=nil && e.node_by_id(&g,element.from_node).type_name=="[]Item")
    }
    make_call:=operator_store_input(&g,"items")
    testing.expect(t,make_call!=nil && make_call.kind==.Call && dataflow_value_socket(make_call,true,"map[string]Item")!=nil)
    if make_call!=nil {
        type_arg:=dataflow_value_socket(make_call,false,"typeid")
        testing.expect(t,type_arg!=nil); if type_arg!=nil {
            wire:=e.incoming(&g,make_call.id,type_arg.id)
            testing.expect(t,wire!=nil && e.node_by_id(&g,wire.from_node).kind==.MapType)
        }
    }
    item:=operator_store_input(&g,"item"); testing.expect(t,item!=nil && item.outputs[0].type_name=="Item")
    g=e.body_projection(dataflow_fixture_entry(&catalog,"shadowed_make"),&catalog)
    custom:=dataflow_node(&g,.Call,"make")
    testing.expect(t,custom!=nil && dataflow_value_socket(custom,true,"map[string]int")==nil)
}

@test
break_exits_the_selected_statement_and_skips_the_loop_post :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/context_break_map"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"exits"),&catalog)
    cases:=[]struct{name:string,kind:e.Node_Kind,after:string}{
        {"Break",.Range,"mark(1)"},{"Break outer",.While,"mark(3)"},
        {"Break section",.LabeledBlock,"mark(2)"},{"Break choice",.Branch,"if item < 0 { break section }"},
    }
    for item in cases {
        stop:=dataflow_node(&g,.Break,item.name)
        testing.expectf(t,stop!=nil,"Missing %s",item.name); if stop==nil { continue }
        testing.expect(t,len(stop.inputs)==1 && e.execution_next(&g,stop.id)==0)
        target:=e.node_by_id(&g,stop.break_target)
        testing.expectf(t,target!=nil && target.kind==item.kind,"%s target",item.name); if target==nil { continue }
        after:=e.node_by_id(&g,e.execution_next(&g,target.id))
        testing.expectf(t,after!=nil && after.value==item.after,"%s should resume at %s",item.name,item.after)
        if e.inline_loop(target) { testing.expect(t,switch_test_route(&g,stop,"Exit")==after) }
        else { testing.expect(t,len(stop.outputs)==0) }
        if target.kind==.While { testing.expect(t,target.loop_post!=0 && after!=nil && after.id!=target.loop_post) }
    }
}
