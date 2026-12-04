package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

declaration_test_node :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,scope:e.Id,name,type_name:string) -> e.Id {
    id:=e.create_node(p,g,.Declare,scope,{},type_name)
    testing.expect(t,e.record_variable_name(g,id,name)=="")
    return id
}

declaration_test_value_socket :: proc(n:^e.Node) -> ^e.Socket {
    for &socket in n.outputs { if socket.kind==.Value { return &socket } }
    return nil
}

@test
declaration_execution_allocates_zeroed_storage_before_pointer_mutation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    declaration:=declaration_test_node(t,&p,g,g.root_scope,"value","i32"); node:=e.node_by_id(g,declaration)
    testing.expect(t,len(node.inputs)==1 && node.inputs[0].kind==.Execution && len(node.outputs)==2 && node.outputs[0].kind==.Execution && node.outputs[1].type_name=="i32","Declare exposes exec / then and its typed value without a Store initializer")
    address:=read_address_fixture_read(t,&p,g,"value","i32"); testing.expect(t,e.set_read_address(g,address,true)=="")
    read:=read_address_fixture_read(t,&p,g,"value","i32")
    before:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    mutate:=e.create_call(&p,g,g.root_scope,{},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
    after:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,declaration,0,before,0)=="","Declaration output can supply a value consumer after its execution")
    testing.expect(t,e.connect_value(&p,g,address,0,mutate,0)==""); testing.expect(t,e.connect_value(&p,g,read,0,after,0)=="")
    for pair in ([][2]e.Id{{entry,declaration},{declaration,before},{before,mutate},{mutate,after}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    root:=test_root(t,"declaration-zero-mutation")
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); found:=false
    for file in files { found=found || strings.contains(file.content,"value: i32") }; testing.expect(t,found,"Generation emits an explicit zeroed typed declaration")
    store_test_run(t,&p,root,"package main\nimport \"core:fmt\"\nmutate :: proc(value:^i32) { value^ = 42 }\nreport :: proc(value:i32) { fmt.printf(\"declaration-value: %d\\n\",value) }\n","declaration-value: 0\ndeclaration-value: 42")
}

@test
declaration_accepts_ordered_function_result_stores :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    declaration:=declaration_test_node(t,&p,g,g.root_scope,"value","i32"); before:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    produce:=e.create_call(&p,g,g.root_scope,{},0,"produce",nil,[]e.Parameter{{name="result",type_name="i32"}})
    store:=store_test_named(&p,g,g.root_scope,.Assign,"value","i32"); testing.expect(t,e.record_variable_name(g,store,"value")=="")
    after:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil); read:=read_address_fixture_read(t,&p,g,"value","i32")
    testing.expect(t,e.connect_value(&p,g,declaration,0,before,0)==""); testing.expect(t,e.connect_value(&p,g,produce,0,store,0)==""); testing.expect(t,e.connect_value(&p,g,read,0,after,0)=="")
    for pair in ([][2]e.Id{{entry,declaration},{declaration,before},{before,produce},{produce,store},{store,after}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    testing.expect(t,e.execution_next(g,produce)==store && e.execution_next(g,store)==after,"The result write executes between its producer and the following consumer")
    testing.expect(t,store_test_input(g,store).kind==.Value && e.folded_store_owner(g,store)==produce,"The ordered write folds into its call card without losing its typed initializer")
    root:=test_root(t,"declaration-function-store"); store_test_run(t,&p,root,"package main\nimport \"core:fmt\"\nproduce :: proc() -> i32 { return 42 }\nreport :: proc(value:i32) { fmt.printf(\"declared-store: %d\\n\",value) }\n","declared-store: 0\ndeclared-store: 42")
}

@test
declaration_values_and_addresses_require_execution_before_use :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    for direct in ([]bool{false,true}) { for late in ([]bool{false,true}) {
        p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
        declaration:=declaration_test_node(t,&p,g,g.root_scope,"future","i32")
        report:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        source:=declaration
        if !direct { source=read_address_fixture_read(t,&p,g,"future","i32") }
        testing.expect(t,e.connect_value(&p,g,source,0,report,0)==""); testing.expect(t,e.connect_exec(&p,g,entry,report)=="")
        if late { testing.expect(t,e.connect_exec(&p,g,report,declaration)=="") }
        _,d:=e.generate(&p,test_root(t,"declaration-before-use")); testing.expect(t,len(d)>0,"Neither a Read nor the declaration value can make missing or later execution available")
    } }
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    declaration:=declaration_test_node(t,&p,g,g.root_scope,"future","i32"); address:=read_address_fixture_read(t,&p,g,"future","i32")
    testing.expect(t,e.set_read_address(g,address,true)=="")
    mutate:=e.create_call(&p,g,g.root_scope,{},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,address,0,mutate,0)==""); testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,mutate)==""); testing.expect(t,e.connect_exec(&p,g,mutate,declaration)=="")
    _,d:=e.generate(&p,test_root(t,"declaration-address-before-use")); testing.expect(t,len(d)>0,"Taking an address cannot expose storage before its declaration executes")
}

@test
declaration_scoped_shadowing_and_loop_reinitialization_compile :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    outer:=declaration_test_node(t,&p,g,g.root_scope,"value","i32")
    outer_address:=read_address_fixture_read(t,&p,g,"value","i32"); testing.expect(t,e.set_read_address(g,outer_address,true)=="")
    mutation:=e.create_call(&p,g,g.root_scope,{},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil); testing.expect(t,e.connect_value(&p,g,outer_address,0,mutation,0)=="")
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,"true"); body:=e.node_by_id(g,branch).body_scope
    inner:=declaration_test_node(t,&p,g,body,"value","i32"); inner_read:=read_address_fixture_read(t,&p,g,"value","i32",body)
    inside:=e.create_call(&p,g,body,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil); testing.expect(t,e.connect_value(&p,g,inner_read,0,inside,0)=="")
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,body).entry,inner)==""); testing.expect(t,e.connect_exec(&p,g,inner,inside)=="")
    loop:=e.create_node(&p,g,.Range,g.root_scope,{}); testing.expect(t,e.connect_value(&p,g,lit(&p,g,g.root_scope,"0"),0,loop,0)==""); testing.expect(t,e.connect_value(&p,g,lit(&p,g,g.root_scope,"2"),0,loop,1)=="")
    loop_scope:=e.node_by_id(g,loop).body_scope; counter:=declaration_test_node(t,&p,g,loop_scope,"counter","i32"); loop_read:=read_address_fixture_read(t,&p,g,"counter","i32",loop_scope); loop_address:=read_address_fixture_read(t,&p,g,"counter","i32",loop_scope); testing.expect(t,e.set_read_address(g,loop_address,true)=="")
    loop_before:=e.create_call(&p,g,loop_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil); loop_mutate:=e.create_call(&p,g,loop_scope,{},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,loop_read,0,loop_before,0)==""); testing.expect(t,e.connect_value(&p,g,loop_address,0,loop_mutate,0)=="")
    for pair in ([][2]e.Id{{e.scope_by_id(g,loop_scope).entry,counter},{counter,loop_before},{loop_before,loop_mutate}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    after:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil); outer_read:=read_address_fixture_read(t,&p,g,"value","i32"); testing.expect(t,e.connect_value(&p,g,outer_read,0,after,0)=="")
    for pair in ([][2]e.Id{{entry,outer},{outer,mutation},{mutation,branch},{branch,loop},{loop,after}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    testing.expect(t,e.connect_value(&p,g,inner,0,after,0)!="","A branch declaration cannot leak into its parent scope")
    root:=test_root(t,"declaration-scopes-loop"); store_test_run(t,&p,root,"package main\nimport \"core:fmt\"\nmutate :: proc(value:^i32) { value^ = 42 }\nreport :: proc(value:i32) { fmt.printf(\"scoped-declaration: %d\\n\",value) }\n","scoped-declaration: 0\nscoped-declaration: 0\nscoped-declaration: 0\nscoped-declaration: 42")
}

@test
declaration_name_and_type_edits_update_bound_values_addresses_and_preserve_wires :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    declaration:=declaration_test_node(t,&p,g,g.root_scope,"value","i32"); read:=read_address_fixture_read(t,&p,g,"value","i32"); address:=read_address_fixture_read(t,&p,g,"value","i32"); testing.expect(t,e.set_read_address(g,address,true)=="")
    assignment:=store_test_named(&p,g,g.root_scope,.Assign,"value","i32"); testing.expect(t,e.record_variable_name(g,assignment,"value")=="")
    consume:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil); mutate:=e.create_call(&p,g,g.root_scope,{},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,read,0,consume,0)==""); testing.expect(t,e.connect_value(&p,g,address,0,mutate,0)=="")
    old_links:=make([]e.Link,len(g.links)); copy(old_links,g.links[:]); decl_socket:=declaration_test_value_socket(e.node_by_id(g,declaration)).id; read_socket:=e.node_by_id(g,read).outputs[0].id; address_socket:=e.node_by_id(g,address).outputs[0].id
    testing.expect(t,e.record_variable_name(g,declaration,"worker")=="")
    for id in ([]e.Id{read,address,assignment}) { n:=e.node_by_id(g,id); testing.expect(t,n.name=="worker" && n.callee_id==declaration,"Renaming a declaration updates each bound use") }
    testing.expect(t,e.record_declaration_type(g,declaration,"i64")=="")
    testing.expect(t,e.node_by_id(g,read).type_name=="i64" && e.node_by_id(g,address).outputs[0].type_name=="^i64" && store_test_input(g,assignment).type_name=="i64","Changing declaration type refreshes Read values, addresses, and Store targets")
    testing.expect(t,declaration_test_value_socket(e.node_by_id(g,declaration)).id==decl_socket && e.node_by_id(g,read).outputs[0].id==read_socket && e.node_by_id(g,address).outputs[0].id==address_socket,"Type editing preserves every existing typed output identity")
    for link,index in g.links { testing.expect(t,link.id==old_links[index].id && link.broken,"Type changes retain incompatible wires visibly") }
    testing.expect(t,e.record_declaration_type(g,declaration,"i32")==""); for link in g.links { testing.expect(t,!link.broken,"Restoring the original type repairs existing connections") }
}

@test
declaration_raw_type_drafts_roundtrip_history_duplicates_and_readonly_protection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    declaration:=declaration_test_node(t,&p,g,g.root_scope,"local","i32"); read:=read_address_fixture_read(t,&p,g,"local","i32"); testing.expect(t,e.set_read_address(g,read,true)=="")
    history:e.History; e.checkpoint(&history,&p)
    for invalid in ([]string{"","bad type","i32; other: i32","i32 = 42"}) {
        testing.expect(t,e.record_declaration_type(g,declaration,invalid)!="" && e.declaration_type_error(e.node_by_id(g,declaration))!="","Invalid type drafts receive actionable validation")
        testing.expect(t,e.node_by_id(g,declaration).type_name==invalid,"The type field retains exactly what the user typed")
        _,d:=e.generate(&p,test_root(t,"declaration-type-draft")); testing.expect(t,len(d)>0,"An invalid declaration type blocks generation even when its node is disconnected")
    }
    root:=test_root(t,"declaration-draft-history"); testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err==""); testing.expect(t,e.node_by_id(e.graph_by_id(&loaded,gid),declaration).type_name=="i32 = 42","Save/reopen preserves unfinished declaration type text")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,declaration).type_name=="i32" && e.node_by_id(g,read).outputs[0].type_name=="^i32","Undo restores declaration and bound pointer type together")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,declaration).type_name=="i32 = 42","Redo restores the raw invalid draft")
    testing.expect(t,e.record_declaration_type(g,declaration,"[3]i32")==""); testing.expect(t,e.node_by_id(g,read).type_name=="[3]i32" && e.node_by_id(g,read).outputs[0].type_name=="^[3]i32","A complete aggregate type is accepted and derives its pointer type")
    copied:=e.duplicate_nodes(&p,g,[]e.Id{declaration,read}); copied_declaration,copied_read:e.Id
    for id in copied { n:=e.node_by_id(g,id); if n.kind==.Declare { copied_declaration=id }; if n.kind==.Read { copied_read=id } }
    testing.expect(t,copied_declaration!=0 && copied_read!=0 && e.node_by_id(g,copied_read).callee_id==copied_declaration,"Duplicating a Declare/Read pair remaps storage identity")
    testing.expect(t,e.record_variable_name(g,copied_declaration,"copy")==""); testing.expect(t,e.node_by_id(g,copied_read).name=="copy" && e.node_by_id(g,read).name=="local","A copied declaration renames its own checked Read independently")
    g.read_only=true; before:=e.snapshot(&p); testing.expect(t,e.record_declaration_type(g,declaration,"string")!="" && e.record_variable_name(g,declaration,"changed")!="","Source graphs reject both declaration field edits"); testing.expect(t,string(e.snapshot(&p))==string(before),"Read-only edits leave the entire graph unchanged")
}

@test
declaration_source_projection_separates_explicit_declarations_from_initialized_stores :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/declarations"); filename:=e.join_path(root,"main.odin"); before,_:=os.read_entire_file(filename,context.allocator)
    catalog:=e.build_catalog(root,&e.Config{target="windows_amd64"}); entry:=dataflow_fixture_entry(&catalog,"declaration_view"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog); outer:=dataflow_node(&g,.Declare,"local",g.root_scope); record:=dataflow_node(&g,.Declare,"record",g.root_scope); initialized:=dataflow_node(&g,.Variable,"initialized",g.root_scope); typed_initialized:=dataflow_node(&g,.Variable,"typed_initialized",g.root_scope)
    testing.expect(t,g.read_only && outer!=nil && record!=nil && initialized!=nil && typed_initialized!=nil,"Source zero-initialized declarations receive Declare cards while assigned values retain Store cards")
    if outer==nil || record==nil || initialized==nil || typed_initialized==nil { return }
    testing.expect(t,e.scope_exec_start(&g,g.root_scope)==outer.id,"The declaration is the first step in its actual execution order")
    consumer:=e.node_by_id(&g,e.execution_next(&g,outer.id)); testing.expect(t,consumer!=nil && consumer.kind==.Call && consumer.name=="consume","Declare executes before the first use of its storage")
    for node in g.nodes { if node.kind==.Declare {
        testing.expect(t,len(node.inputs)==1 && node.inputs[0].kind==.Execution && len(node.outputs)==2 && node.outputs[0].kind==.Execution && node.outputs[1].kind==.Value,"Every source Declare has order sockets plus its typed value")
        testing.expect(t,e.incoming(&g,node.id,node.inputs[0].id)!=nil,"Every source declaration is placed in its execution chain")
    } }
    testing.expect(t,outer.type_name=="i32" && record.type_name=="Record" && store_test_input(&g,initialized.id).kind==.Value && e.execution_next(&g,initialized.id)!=0,"Fields retain explicit source types and initialized Store executes before its consumer")
    testing.expect(t,typed_initialized.type_name=="i32" && len(typed_initialized.inputs)==2 && typed_initialized.inputs[0].kind==.Execution && store_test_input(&g,typed_initialized.id).kind==.Value && e.execution_next(&g,typed_initialized.id)!=0,"An explicit type plus a source initializer remains an ordered typed Store")
    testing.expect(t,initialized.operation==":=" && typed_initialized.operation=="=","Initialized source declarations retain their inferred or explicitly typed assignment operator")
    for scope in g.scopes { horizontal_test_scope(t,&g,scope.id) }
    after,_:=os.read_entire_file(filename,context.allocator); testing.expect(t,string(before)==string(after),"Source projection preserves the file verbatim")
}
