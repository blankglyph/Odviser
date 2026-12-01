package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
when_shares_active_declarations_and_defers_with_the_enclosing_block :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    for target in ([]string{"windows_amd64","linux_amd64"}) {
        catalog:=e.build_catalog(e.absolute_path("tests/fixtures/when_fallback_struct"),&e.Config{target=target})
        g:=e.body_projection(dataflow_fixture_entry(&catalog,"on_platform"),&catalog)
        outer:=dataflow_node(&g,.When,"Compile-time When",g.root_scope)
        testing.expect(t,outer!=nil && outer.else_scope!=0); if outer==nil { continue }
        condition:=dataflow_value_socket(outer,false,"bool","condition")
        testing.expect(t,condition!=nil && condition.default_value=="ODIN_OS == .Windows")
        windows:=dataflow_node(&g,.ImplicitSelector,".Windows",outer.when_condition_scope)
        testing.expect(t,outer.when_condition_scope!=0 && windows!=nil && windows.type_name=="runtime.Odin_OS_Type")
        nested:=dataflow_node(&g,.When,"Compile-time When",outer.else_scope)
        testing.expect(t,nested!=nil); if nested==nil { continue }
        win:=target=="windows_amd64"
        active:=outer.body_scope if win else nested.body_scope
        store:=dataflow_node(&g,.Variable,"value",active)
        read:=dataflow_node(&g,.Read,"value",g.root_scope)
        testing.expect(t,store!=nil && read!=nil && read.callee_id==store.id)
        first:=dataflow_node(&g,.Defer,"Defer",g.root_scope)
        inner:=dataflow_node(&g,.Defer,"Defer",outer.body_scope)
        testing.expect(t,first!=nil && inner!=nil && inner.previous_defer==first.id)
        if first!=nil && inner!=nil {
            for node in g.nodes { if node.kind==.Defer && node.scope==g.root_scope && node.id!=first.id {
                testing.expect(t,node.previous_defer==(inner.id if win else first.id))
            } }
        }
        g=e.body_projection(dataflow_fixture_entry(&catalog,"on_type"),&catalog)
        gate:=dataflow_node(&g,.When,"Compile-time When")
        choice:=dataflow_node(&g,.Read,"choice",g.root_scope)
        testing.expect(t,gate!=nil && choice!=nil && choice.type_name=="int" && choice.callee_id==gate.id)
    }
    config:=e.Config{target="windows_amd64"}; append(&config.defines,"ODVISER_TEST_FEATURE=true")
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/when_fallback_struct"),&config)
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"on_config"),&catalog)
    gate:=dataflow_node(&g,.When,"Compile-time When"); actual:=dataflow_node(&g,.Read,"result",g.root_scope)
    testing.expect(t,gate!=nil && actual!=nil && actual.callee_id!=0 && e.node_by_id(&g,actual.callee_id).scope==gate.body_scope)
}

@test
or_else_consumes_the_last_status_and_preserves_all_payloads :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/when_fallback_struct"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"fallbacks"),&catalog)
    for node in g.nodes { testing.expect(t,node.kind!=.Source) }
    lookup:=operator_store_input(&g,"lookup")
    testing.expect(t,lookup!=nil && lookup.kind==.OrElse && lookup.type_name=="int"); if lookup==nil { return }
    status:=collection_operand(t,&g,lookup,"status")
    testing.expect(t,status!=nil && status.kind==.Field && dataflow_value_socket(status,true,"bool","ok")!=nil)
    fallback:=dataflow_node(&g,.Call,"read_number",lookup.body_scope)
    testing.expect(t,fallback!=nil && e.scope_exec_start(&g,lookup.body_scope)==fallback.id)
    testing.expect(t,dataflow_node(&g,.Call,"read_number",g.root_scope)==nil)
    pair:=operator_store_input(&g,"pair"); text:=operator_store_input(&g,"text")
    testing.expect(t,pair!=nil && pair==text && dataflow_value_socket(pair,false,"bool","status")!=nil)
    testing.expect(t,dataflow_value_socket(pair,true,"i32","value1")!=nil && dataflow_value_socket(pair,true,"string","value2")!=nil)
    if pair!=nil { testing.expect(t,dataflow_node(&g,.Call,"replacement",pair.body_scope)!=nil) }
    failed:=operator_store_input(&g,"result")
    testing.expect(t,dataflow_value_socket(failed,false,"rawptr","status")!=nil)
    assertion:=operator_store_input(&g,"assertion")
    member:=collection_operand(t,&g,assertion,"fallback"); testing.expect(t,member!=nil && member.kind==.ImplicitSelector && member.type_name=="State")
    checked:=operator_store_input(&g,"checked")
    testing.expect(t,checked!=nil && checked.type_name=="int")
    if checked!=nil { failed_call:=dataflow_node(&g,.Call,"panic",checked.body_scope); testing.expect(t,failed_call!=nil && len(failed_call.outputs)==0) }
    contents:=operator_store_input(&g,"contents"); loaded:=collection_operand(t,&g,contents,"status")
    testing.expect(t,contents!=nil && contents.type_name=="string" && loaded!=nil && loaded.name=="#load" && loaded.outputs[1].name=="found")
    for &node in g.nodes { if node.kind==.OrElse && node.value=="status() or_else panic(\"failed\")" {
        testing.expect(t,len(node.outputs)==1 && node.outputs[0].kind==.Execution && dataflow_value_socket(&node,false,"bool","status")!=nil)
    } }
}

@test
local_structs_project_grouped_fields_nested_types_and_typed_reads :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/when_fallback_struct"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"structures"),&catalog)
    for node in g.nodes { testing.expect(t,node.kind!=.Source) }
    typ:=operator_store_input(&g,"Record")
    testing.expect(t,typ!=nil && typ.kind==.StructType && typ.operation=="struct #packed" && typ.outputs[0].type_name=="typeid"); if typ==nil { return }
    testing.expect(t,len(typ.inputs)==4 && typ.inputs[0].name=="x" && typ.inputs[1].name=="y" && typ.inputs[1].default_value=="i16")
    slice:=collection_operand(t,&g,typ,"items"); nested:=collection_operand(t,&g,slice,"element type")
    testing.expect(t,nested!=nil && nested.kind==.StructType && nested.inputs[0].default_value=="int")
    member:=dataflow_node(&g,.ImplicitSelector,".Ready")
    testing.expect(t,member!=nil && member.type_name=="State")
    positional:=operator_store_input(&g,"positional"); member=collection_operand(t,&g,positional,"state")
    testing.expect(t,member!=nil && member.kind==.ImplicitSelector && member.type_name=="State")
    for item in ([][2]string{{"width","i16"},{"state","State"},{"offset","u32"},{"promoted","State"}}) {
        selected:=operator_store_input(&g,item[0]); testing.expect(t,selected!=nil && selected.type_name==item[1])
    }
    anonymous:=operator_store_input(&g,"anonymous")
    typ=collection_operand(t,&g,anonymous,"type"); testing.expect(t,typ!=nil && typ.kind==.StructType)
    empty:=operator_store_input(&g,"empty"); testing.expect(t,empty!=nil && empty.kind==.StructType && len(empty.inputs)==0)
}
