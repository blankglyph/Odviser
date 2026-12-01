package acceptance

import "core:testing"
import "core:mem"
import e "../src/engine"

@test
procedure_root_stays_separate_from_relationships_and_internal_flow :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=dataflow_fixture_catalog()
    entry:=dataflow_fixture_entry(&catalog,"main")
    testing.expect(t,entry!=nil,"Fixture main is indexed"); if entry==nil { return }
    has_calls:=false
    for relation in catalog.relations { if relation.from_key==entry.key && relation.kind==.Call { has_calls=true } }
    testing.expect(t,has_calls,"The selected procedure has relationship neighbors")
    body:=e.body_projection(entry,&catalog)
    testing.expect(t,len(body.nodes)>1,"The selected procedure has internal flow")
    root:=e.procedure_root_projection(entry)
    testing.expect(t,root.read_only && len(root.nodes)==1 && len(root.links)==0,"Root flow shows only the selected procedure without relationship or body nodes")
    testing.expect(t,len(root.scopes)==1 && root.root_scope!=0)
    if len(root.nodes)!=1 || len(root.scopes)!=1 { return }
    node:=&root.nodes[0]
    testing.expect(t,node.kind==.Call && node.name=="main" && node.callee==entry.key,"Tab can enter the single main procedure card")
    testing.expect(t,node.source==entry.source && node.value==entry.signature,"Procedure source and signature remain available")
    testing.expect(t,node.scope==root.root_scope && root.scopes[0].entry==node.id)
    testing.expect(t,len(node.inputs)==0 && len(node.outputs)==0,"main has no invented relationship or execution sockets")
    rebuilt:=e.procedure_root_projection(entry)
    testing.expect(t,rebuilt.id==root.id && rebuilt.root_scope==root.root_scope && rebuilt.nodes[0].id==node.id && rebuilt.nodes[0].position==node.position,"Root node identity and initial layout are stable")
}

@test
procedure_root_exposes_only_typed_parameter_and_result_sockets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=dataflow_fixture_catalog()
    entry:=dataflow_fixture_entry(&catalog,"first_nonempty_path")
    testing.expect(t,entry!=nil); if entry==nil { return }
    root:=e.procedure_root_projection(entry)
    testing.expect(t,root.read_only && len(root.nodes)==1 && len(root.links)==0)
    if len(root.nodes)!=1 { return }
    node:=&root.nodes[0]
    testing.expect(t,node.kind==.Call && node.callee==entry.key)
    testing.expect(t,len(node.inputs)==1 && len(node.outputs)==1,"Procedure interface has only its one input and one result")
    if len(node.inputs)!=1 || len(node.outputs)!=1 { return }
    testing.expect(t,node.inputs[0].kind==.Value && node.inputs[0].name=="paths" && node.inputs[0].type_name=="[]string","Left input is the actual typed procedure parameter")
    testing.expect(t,node.outputs[0].kind==.Value && node.outputs[0].type_name=="string","Right output is the actual typed procedure result")
    testing.expect(t,len(root.params)==1 && len(root.results)==1 && root.params[0].name=="paths" && root.results[0].type_name=="string")
    rebuilt:=e.procedure_root_projection(entry)
    testing.expect(t,rebuilt.nodes[0].inputs[0].id==node.inputs[0].id && rebuilt.nodes[0].outputs[0].id==node.outputs[0].id,"Interface socket identity is stable across rebuilds")
    invalid:=e.Catalog_Entry{kind=.Type,name="Config"}
    empty:=e.procedure_root_projection(&invalid)
    testing.expect(t,empty.read_only && len(empty.nodes)==0 && len(empty.links)==0,"Non-procedure declarations cannot introduce relationship cards into Visual Code mode")
}
