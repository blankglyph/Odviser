package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

collection_operand :: proc(t:^testing.T,g:^e.Graph,node:^e.Node,pin:string) -> ^e.Node {
    if node!=nil { for input in node.inputs { if input.name==pin {
        if wire:=e.incoming(g,node.id,input.id); wire!=nil { return e.node_by_id(g,wire.from_node) }
    } } }
    testing.expectf(t,false,"Expected a wired %s operand",pin)
    return nil
}

enclosing_procedure_scope :: proc(g:^e.Graph,scope:e.Id) -> e.Id {
    for current:=e.scope_by_id(g,scope); current!=nil; current=e.scope_by_id(g,current.parent) {
        if owner:=e.node_by_id(g,current.owner); owner!=nil && owner.kind==.ProcedureLiteral { return current.id }
    }
    return g.root_scope
}

@test
collection_types_expose_bounds_and_nested_types :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/collection_procedure"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"collection_types"),&catalog)
    for node in g.nodes { testing.expect(t,node.kind!=.Source) }
    grid:=operator_store_input(&g,"Grid")
    testing.expect(t,grid!=nil && grid.kind==.ArrayType && grid.inputs[0].default_value=="Width + 1")
    slice:=collection_operand(t,&g,grid,"element type")
    testing.expect(t,slice!=nil && slice.kind==.SliceType && len(slice.inputs)==1)
    bounded:=collection_operand(t,&g,slice,"element type")
    testing.expect(t,bounded!=nil && bounded.kind==.DynamicArrayType && bounded.inputs[0].name=="capacity" &&
        bounded.inputs[0].default_value=="8" && bounded.inputs[1].default_value=="u16")
    indexed:=operator_store_input(&g,"Per_Mode")
    testing.expect(t,indexed!=nil && indexed.kind==.ArrayType && indexed.inputs[0].default_value=="Mode")
    dynamic_type:=collection_operand(t,&g,indexed,"element type")
    testing.expect(t,dynamic_type!=nil && dynamic_type.kind==.DynamicArrayType && len(dynamic_type.inputs)==1)
    mapping:=collection_operand(t,&g,dynamic_type,"element type")
    testing.expect(t,mapping!=nil && mapping.kind==.MapType && mapping.inputs[0].default_value=="string")
    converted:=operator_store_input(&g,"bytes")
    testing.expect(t,converted!=nil && converted.kind==.Cast && converted.type_name=="[]u8")
    destination:=collection_operand(t,&g,converted,"type")
    testing.expect(t,destination!=nil && destination.kind==.SliceType)
    for item in ([][2]string{{"Points","#soa[dynamic]Point"},{"Vector","#simd[4]f32"}}) {
        node:=operator_store_input(&g,item[0]); testing.expect(t,node!=nil && node.type_name==item[1] && node.outputs[0].type_name=="typeid")
    }
    for item in ([][2]string{{"slice","[]i64"},{"dynamic_items","[dynamic]Point"}}) {
        call:=operator_store_input(&g,item[0]); testing.expect(t,call!=nil && call.kind==.Call && dataflow_value_socket(call,true,item[1])!=nil)
        typ:=collection_operand(t,&g,call,"arg0"); testing.expect(t,typ!=nil && typ.type_name==item[1] && typ.outputs[0].type_name=="typeid")
    }
    allocation:=operator_store_input(&g,"err")
    testing.expect(t,allocation==operator_store_input(&g,"dynamic_items") && dataflow_value_socket(allocation,true,"runtime.Allocator_Error","err")!=nil)
}

@test
procedure_literals_preserve_execution_signatures_and_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/collection_procedure"),&e.Config{target="windows_amd64"})
    g:=e.body_projection(dataflow_fixture_entry(&catalog,"literal_calls"),&catalog)
    for &node in g.nodes {
        testing.expect(t,node.kind!=.Source)
        if node.kind==.ProcedureLiteral { testing.expect(t,len(node.inputs)==0 && len(node.outputs)==1 && node.outputs[0].kind==.Value && node.body_scope!=0) }
    }
    twice:=operator_store_input(&g,"twice")
    testing.expect(t,twice!=nil && twice.kind==.ProcedureLiteral && twice.type_name=="proc(x: int) -> int")
    for &node in g.nodes { if node.kind==.Call && node.name=="twice" {
        testing.expect(t,e.procedure_call_literal(&g,&node)==twice && dataflow_value_socket(&node,true,"int")!=nil)
    } }
    call:=operator_store_input(&g,"number")
    testing.expect(t,call!=nil && call==operator_store_input(&g,"ok") && call.name=="Call procedure literal")
    literal:=e.procedure_call_literal(&g,call); testing.expect(t,literal!=nil); if literal==nil { return }
    testing.expect(t,dataflow_value_socket(call,true,"int","number")!=nil && dataflow_value_socket(call,true,"bool","ok")!=nil)
    scope:=e.scope_by_id(&g,literal.body_scope)
    testing.expect(t,scope!=nil && scope.parent==g.root_scope && scope.owner==literal.id); if scope==nil { return }
    entry:=e.node_by_id(&g,scope.entry)
    testing.expect(t,dataflow_value_socket(entry,true,"int","x")!=nil)
    returned:=dataflow_node(&g,.Return,"Return",scope.id)
    for name in ([]string{"number","ok"}) {
        read:=collection_operand(t,&g,returned,name); testing.expect(t,read!=nil && read.kind==.Read && read.callee_id==scope.entry)
    }
    factor:=dataflow_node(&g,.Read,"Factor")
    stored:=dataflow_node(&g,.Variable,"Factor")
    testing.expect(t,factor!=nil && stored!=nil && factor.callee_id==stored.id)
    nested:=operator_store_input(&g,"nested"); testing.expect(t,nested!=nil && nested.scope==scope.id && nested.body_scope!=scope.id)
    callback:=dataflow_node(&g,.Call,"callback"); testing.expect(t,callback!=nil && dataflow_value_socket(callback,true,"int")!=nil && e.procedure_call_literal(&g,callback)==nil)
    apply:=dataflow_node(&g,.Call,"apply")
    passed:=collection_operand(t,&g,apply,"callback"); testing.expect(t,passed!=nil && passed.kind==.ProcedureLiteral)
    for wire in g.links {
        from:=e.node_by_id(&g,wire.from_node); to:=e.node_by_id(&g,wire.to_node)
        if port:=e.socket_by_id(from,wire.from_socket,true); port.kind==.Execution {
            testing.expect(t,enclosing_procedure_scope(&g,from.scope)==enclosing_procedure_scope(&g,to.scope))
        }
    }
}
