package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

read_address_fixture_read :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,name,type_name:string,scope:e.Id=0) -> e.Id {
    target_scope:=scope; if target_scope==0 { target_scope=g.root_scope }
    id:=e.create_node(p,g,.Read,target_scope,{},type_name)
    testing.expect(t,e.record_variable_name(g,id,name)=="")
    return id
}

@test
read_address_compiles_pointer_to_actual_store_and_independent_value_read :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    store:=store_test_named(&p,g,g.root_scope,.Variable,"value","i32"); variable_test_default(t,g,store,"7")
    address:=read_address_fixture_read(t,&p,g,"value","i32"); value:=read_address_fixture_read(t,&p,g,"value","i32")
    socket:=e.node_by_id(g,address).outputs[0].id
    testing.expect(t,e.set_read_address(g,address,true)=="")
    address_node:=e.node_by_id(g,address); value_node:=e.node_by_id(g,value)
    testing.expect(t,address_node.read_address && address_node.type_name=="i32" && e.read_output_type(address_node)=="^i32" && address_node.outputs[0].type_name=="^i32" && address_node.outputs[0].name=="address","Checking Read outputs an address while retaining the variable's base type")
    testing.expect(t,!value_node.read_address && value_node.outputs[0].type_name=="i32" && address_node.outputs[0].id==socket,"A second Read still outputs its value and the checked socket retains identity")
    mutate:=e.create_call(&p,g,g.root_scope,{},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
    report:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,address,0,mutate,0)==""); testing.expect(t,e.connect_value(&p,g,value,0,report,0)=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,store,mutate,report})
    root:=test_root(t,"read-address-mutation")
    store_test_run(t,&p,root,"package main\nimport \"core:fmt\"\nmutate :: proc(value:^i32) { value^ = 42 }\nreport :: proc(value:i32) { if value!=42 { panic(\"Address must point at actual storage\") }; fmt.printf(\"read-address-result: %d\\n\",value) }\n","read-address-result: 42")
}

@test
read_address_toggle_and_retarget_revalidate_wires_without_replacing_sockets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    first:=store_test_named(&p,g,g.root_scope,.Variable,"first","i32"); variable_test_default(t,g,first,"7")
    second:=store_test_named(&p,g,g.root_scope,.Variable,"second","i64"); variable_test_default(t,g,second,"9")
    pointer:=store_test_named(&p,g,g.root_scope,.Variable,"pointer","^i32"); variable_test_default(t,g,pointer,"nil")
    read:=read_address_fixture_read(t,&p,g,"first","i32"); socket:=e.node_by_id(g,read).outputs[0].id
    consumer:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,read,0,consumer,0)==""); link_id:=g.links[0].id
    testing.expect(t,e.set_read_address(g,read,true)=="" && len(g.links)==1 && g.links[0].id==link_id && g.links[0].broken,"A type-changing checkbox keeps incompatible wires visible and marks them broken")
    testing.expect(t,e.set_read_address(g,read,false)=="" && !g.links[0].broken && e.node_by_id(g,read).outputs[0].id==socket,"Unchecking restores the original typed wire and socket")
    testing.expect(t,e.record_variable_name(g,read,"second")=="" && e.node_by_id(g,read).type_name=="i64" && e.read_output_type(e.node_by_id(g,read))=="i64" && g.links[0].broken,"Retargeting Read refreshes its actual variable type and validates wires")
    testing.expect(t,e.set_read_address(g,read,true)=="" && e.read_output_type(e.node_by_id(g,read))=="^i64","Address mode follows the newly selected variable")
    testing.expect(t,e.record_variable_name(g,read,"first")=="" && e.node_by_id(g,read).read_address && e.read_output_type(e.node_by_id(g,read))=="^i32","Changing the variable keeps address mode selected")
    testing.expect(t,e.set_read_address(g,read,false)=="" && !g.links[0].broken,"Returning to the original value type repairs the wire")
    pointer_read:=read_address_fixture_read(t,&p,g,"pointer","^i32")
    testing.expect(t,e.set_read_address(g,pointer_read,true)=="" && e.node_by_id(g,pointer_read).type_name=="^i32" && e.read_output_type(e.node_by_id(g,pointer_read))=="^^i32","Taking a pointer variable's address adds a pointer level")
    testing.expect(t,e.record_variable_name(g,first,"renamed")=="" && e.node_by_id(g,read).name=="renamed" && e.node_by_id(g,read).callee_id==first,"Store rename retains the bound Read and its address state")
}

@test
read_address_roundtrips_history_duplicate_and_older_project_defaults :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    store:=store_test_named(&p,g,g.root_scope,.Variable,"value","i32"); variable_test_default(t,g,store,"7")
    read:=read_address_fixture_read(t,&p,g,"value","i32"); socket:=e.node_by_id(g,read).outputs[0].id
    old_json,_:=strings.replace_all(string(e.snapshot(&p)),"\"read_address\": false,","")
    old_json,_=strings.replace_all(old_json,"\"read_address\": false","")
    testing.expect(t,!strings.contains(old_json,"read_address"),"Legacy fixture actually omits the new field")
    legacy:e.Project; testing.expect(t,e.restore(transmute([]u8)old_json,&legacy))
    legacy_read:=e.node_by_id(e.graph_by_id(&legacy,gid),read)
    testing.expect(t,!legacy_read.read_address && legacy_read.outputs[0].type_name=="i32","Projects without the new setting keep value Read behavior")
    history:e.History; e.checkpoint(&history,&p); testing.expect(t,e.set_read_address(g,read,true)=="")
    root:=test_root(t,"read-address-history"); testing.expect(t,e.save_project(root,&p)==""); loaded,error:=e.load_project(root); testing.expect(t,error=="")
    loaded_read:=e.node_by_id(e.graph_by_id(&loaded,gid),read)
    testing.expect(t,loaded_read.read_address && loaded_read.type_name=="i32" && loaded_read.outputs[0].type_name=="^i32" && loaded_read.outputs[0].id==socket,"Save/reopen preserves address mode and socket identity")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,!e.node_by_id(g,read).read_address && e.read_output_type(e.node_by_id(g,read))=="i32","Undo restores value mode")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,read).read_address && e.read_output_type(e.node_by_id(g,read))=="^i32","Redo restores address mode")
    copied:=e.duplicate_nodes(&p,g,[]e.Id{read}); testing.expect(t,len(copied)==1); if len(copied)!=1 { return }
    copied_read:=e.node_by_id(g,copied[0]); testing.expect(t,copied_read.read_address && copied_read.callee_id==store && copied_read.outputs[0].id!=socket && e.read_output_type(copied_read)=="^i32","Duplicating a checked Read preserves its binding and independently allocated pointer socket")
    testing.expect(t,e.set_read_address(g,copied_read.id,false)=="" && e.node_by_id(g,read).read_address,"Each duplicated Read controls address mode independently")
}

@test
read_address_rejects_nonaddressable_parameters_and_readonly_edits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="parameter",type_name="i32"}); e.sync_signature(&p,gid)
    read:=read_address_fixture_read(t,&p,g,"parameter","i32")
    testing.expect(t,e.read_address_error(g,e.node_by_id(g,read))!="" && e.set_read_address(g,read,true)!="" && !e.node_by_id(g,read).read_address,"Odin's nonaddressable procedure parameter cannot be checked")
    store:=store_test_named(&p,g,g.root_scope,.Variable,"local","i32"); variable_test_default(t,g,store,"7")
    local:=read_address_fixture_read(t,&p,g,"local","i32"); g.read_only=true
    testing.expect(t,e.set_read_address(g,local,true)!="" && !e.node_by_id(g,local).read_address,"Source graphs cannot be changed through the checkbox API")
    g.read_only=false; testing.expect(t,e.set_read_address(g,store,true)!="","Store does not acquire Read address mode")
}

@test
read_address_source_projection_folds_local_addresses_and_keeps_member_operators :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/read_address"); source:=e.join_path(root,"main.odin"); before,_:=os.read_entire_file(source,context.allocator)
    catalog:=e.build_catalog(root,&e.Config{target="windows_amd64"}); entry:=dataflow_fixture_entry(&catalog,"address_view")
    testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&catalog)
    address_count,value_count,member_count:=0,0,0
    for n in g.nodes {
        if n.kind==.Read && n.name=="local" { if n.read_address { address_count+=1; testing.expect(t,n.type_name=="i32" && n.outputs[0].type_name=="^i32" && n.outputs[0].name=="address","Source &local appears as a checked typed Read") } else { value_count+=1; testing.expect(t,n.outputs[0].type_name=="i32","Ordinary source local reference stays a value Read") } }
        if n.kind==.Read && n.name=="pointer" && n.read_address { testing.expect(t,n.type_name=="^i32" && n.outputs[0].type_name=="^^i32","Source pointer address preserves both pointer levels") }
        if n.name=="&" { member_count+=1; testing.expect(t,n.value=="&record.value" || n.value=="&items[0]","Separate address nodes remain for field and indexed element expressions") }
    }
    testing.expect(t,address_count==1 && value_count==1 && member_count==2,"Each local address folds into its Read while field and element addresses retain separate & nodes")
    testing.expect(t,g.read_only); after,_:=os.read_entire_file(source,context.allocator); testing.expect(t,string(before)==string(after),"Address projection keeps indexed source unchanged")
}
