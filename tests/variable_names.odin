package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

variable_test_default :: proc(t:^testing.T,g:^e.Graph,id:e.Id,value:string) {
    for socket in e.node_by_id(g,id).inputs { if socket.kind==.Value { testing.expect(t,e.set_input_default(g,id,socket.id,value)==""); return } }
    testing.expect(t,false,"Variable node has an initial value")
}

variable_test_read :: proc(p:^e.Project,g:^e.Graph,scope:e.Id,name:string) -> e.Id {
    id:=e.create_node(p,g,.Read,scope,{}); e.node_by_id(g,id).name=name; return id
}

@test
variable_store_rename_preserves_execution_bindings_and_shadowed_locals :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"variable-rename"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    entry:=e.scope_by_id(g,g.root_scope).entry
    outer:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,outer).name="value"; variable_test_default(t,g,outer,"10")
    outer_read:=variable_test_read(&p,g,g.root_scope,"value"); unused_outer:=variable_test_read(&p,g,g.root_scope,"value")
    params:=[]e.Parameter{{name="value",type_name="i32"}}
    before:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil); after:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,"true"); body:=e.node_by_id(g,branch).body_scope
    outer_assign:=e.create_node(&p,g,.Assign,body,{}); e.node_by_id(g,outer_assign).name="value"; variable_test_default(t,g,outer_assign,"20")
    inner:=e.create_node(&p,g,.Variable,body,{}); e.node_by_id(g,inner).name="value"
    inner_assign:=e.create_node(&p,g,.Assign,body,{}); e.node_by_id(g,inner_assign).name="value"; variable_test_default(t,g,inner_assign,"5")
    inner_read:=variable_test_read(&p,g,body,"value"); unused_inner:=variable_test_read(&p,g,body,"value")
    inside:=e.create_call(&p,g,body,{},0,"report",params,nil)
    for pair in ([][2]e.Id{{entry,outer},{outer,before},{before,branch},{e.scope_by_id(g,body).entry,outer_assign},{outer_assign,inner},{inner,inner_assign},{inner_assign,inside},{branch,after}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    testing.expect(t,e.connect_value(&p,g,outer_read,0,before,0)==""); testing.expect(t,e.connect_value(&p,g,outer_read,0,after,0)==""); testing.expect(t,e.connect_value(&p,g,outer_read,0,inner,0)==""); testing.expect(t,e.connect_value(&p,g,inner_read,0,inside,0)=="")
    link_ids:=make([]e.Id,len(g.links)); for link,index in g.links { link_ids[index]=link.id }; outer_socket:=store_test_input(g,outer).id
    testing.expect(t,e.record_variable_name(g,outer,"outer_value")=="")
    for id in ([]e.Id{outer_read,unused_outer,outer_assign}) { n:=e.node_by_id(g,id); testing.expect(t,n.name=="outer_value" && n.callee_id==outer,"Only uses bound to the outer Store follow its rename") }
    for id in ([]e.Id{inner,inner_read,unused_inner,inner_assign}) { testing.expect(t,e.node_by_id(g,id).name=="value","An inner declaration and its shadowed uses keep their own name") }
    testing.expect(t,e.record_variable_name(g,inner,"inner_value")=="")
    for id in ([]e.Id{inner_read,unused_inner,inner_assign}) { n:=e.node_by_id(g,id); testing.expect(t,n.name=="inner_value" && n.callee_id==inner,"The inner Store independently renames its own uses") }
    testing.expect(t,store_test_input(g,outer).id==outer_socket && store_test_input(g,outer).default_value=="10","Renaming keeps the stored value and input socket identity")
    testing.expect(t,len(g.links)==len(link_ids)); for link,index in g.links { testing.expect(t,link.id==link_ids[index] && !link.broken,"Renaming preserves every existing wire") }
    _=os.write_entire_file(e.join_path(root,"helpers.odin"),"package main\nimport \"core:fmt\"\nreport :: proc(value:i32) { fmt.printf(\"variable-flow: %d\\n\",value) }\n")
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.contains(strings.to_string(job.output),"variable-flow: 10\nvariable-flow: 5\nvariable-flow: 20"),"Scoped Store/Read names compile and preserve actual values after rename")
}

@test
variable_name_drafts_validate_unused_nodes_and_roundtrip_with_history :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"variable-draft"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    store:=e.create_node(&p,g,.Variable,g.root_scope,{}); read:=variable_test_read(&p,g,g.root_scope,"value")
    history:e.History; e.checkpoint(&history,&p)
    for invalid in ([]string{"","_","bad name","proc","matrix","typeid","or_else","bit_field"}) {
        testing.expectf(t,e.record_variable_name(g,store,invalid)!="","%s is not a readable variable name",invalid)
        testing.expect(t,e.node_by_id(g,store).name==invalid && e.node_by_id(g,read).name==invalid,"The visible raw draft remains the actual declaration and bound Read name")
        _,d:=e.generate(&p,root); testing.expect(t,len(d)>0,"Invalid variable names block generation even when disconnected")
    }
    testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err==""); testing.expect(t,e.node_by_id(e.graph_by_id(&loaded,gid),store).name=="bit_field","An unfinished name survives save/reopen")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,store).name=="value" && e.node_by_id(g,read).name=="value","Undo restores both declaration and Read names")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,store).name=="bit_field","Redo restores the saved raw draft")
    testing.expect(t,e.record_variable_name(g,store,"restored_value")==""); _,d:=e.generate(&p,root); testing.expect(t,len(d)==0,"Correcting a name restores generation")
    testing.expect(t,e.record_variable_name(g,read,"_")!=""); _,d=e.generate(&p,root); testing.expect(t,len(d)>0,"A disconnected Read cannot use the blank identifier")
    g.read_only=true; original:=e.node_by_id(g,store).name; testing.expect(t,e.record_variable_name(g,store,"changed")!="" && e.node_by_id(g,store).name==original,"Source projections keep their variable names read-only")
}

@test
variable_use_selection_and_duplicate_binding_identity_are_independent :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    first:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,first).name="first"; variable_test_default(t,g,first,"1")
    second:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,second).name="second"; variable_test_default(t,g,second,"2")
    assignment:=e.create_node(&p,g,.Assign,g.root_scope,{}); e.node_by_id(g,assignment).name="first"; variable_test_default(t,g,assignment,"9")
    read:=variable_test_read(&p,g,g.root_scope,"first"); params:=[]e.Parameter{{name="value",type_name="i32"}}; report:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    testing.expect(t,e.connect_exec(&p,g,entry,first)==""); testing.expect(t,e.connect_exec(&p,g,first,second)==""); testing.expect(t,e.connect_exec(&p,g,second,assignment)==""); testing.expect(t,e.connect_exec(&p,g,assignment,report)==""); testing.expect(t,e.connect_value(&p,g,read,0,report,0)=="")
    socket:=e.node_by_id(g,read).outputs[0].id; testing.expect(t,e.record_variable_name(g,read,"second")=="")
    testing.expect(t,e.node_by_id(g,read).callee_id==second && e.node_by_id(g,first).name=="first" && e.node_by_id(g,assignment).name=="first","Editing a Read selects only its own binding")
    testing.expect(t,e.record_variable_name(g,assignment,"second")==""); testing.expect(t,e.node_by_id(g,assignment).callee_id==second && e.node_by_id(g,second).name=="second","Editing an assignment selects its target without renaming the Store")
    testing.expect(t,e.record_variable_name(g,second,"second_value")==""); testing.expect(t,e.node_by_id(g,read).name=="second_value" && e.node_by_id(g,assignment).name=="second_value","Renaming the selected Store updates both uses")
    testing.expect(t,e.node_by_id(g,read).outputs[0].id==socket && e.node_by_id(g,read).type_name=="i32" && len(g.links)==5,"Selecting names preserves socket types and wires")
    duplicated:=e.duplicate_nodes(&p,g,[]e.Id{second,read}); copied_store,copied_read:e.Id
    for id in duplicated { n:=e.node_by_id(g,id); if n.kind==.Variable { copied_store=id }; if n.kind==.Read { copied_read=id } }
    testing.expect(t,copied_store!=0 && copied_read!=0 && e.node_by_id(g,copied_read).callee_id==copied_store,"Duplicating a Store and Read remaps the declaration binding")
    testing.expect(t,e.record_variable_name(g,copied_store,"copy_value")==""); testing.expect(t,e.node_by_id(g,copied_read).name=="copy_value" && e.node_by_id(g,read).name=="second_value","Renaming the copy leaves the original binding independent")
    e.delete_node(g,copied_store); testing.expect(t,e.node_by_id(g,copied_read).callee_id==0,"Deleting a Store clears dangling binding navigation")
}

@test
variable_store_name_collision_draft_preserves_explicit_reference_identity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"variable-collision"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    first:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,first).name="first"; variable_test_default(t,g,first,"1")
    second:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,second).name="second"; variable_test_default(t,g,second,"2")
    first_read:=variable_test_read(&p,g,g.root_scope,"first"); second_read:=variable_test_read(&p,g,g.root_scope,"second")
    params:=[]e.Parameter{{name="value",type_name="i32"}}
    before:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil); after:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil); other:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    for pair in ([][2]e.Id{{entry,first},{first,before},{before,second},{second,after},{after,other}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    testing.expect(t,e.connect_value(&p,g,first_read,0,before,0)==""); testing.expect(t,e.connect_value(&p,g,first_read,0,after,0)==""); testing.expect(t,e.connect_value(&p,g,second_read,0,other,0)=="")
    testing.expect(t,e.record_variable_name(g,first_read,"first")==""); testing.expect(t,e.record_variable_name(g,second_read,"second")=="")
    testing.expect(t,e.record_variable_name(g,first,"second")=="")
    testing.expect(t,e.node_by_id(g,first_read).name=="second" && e.node_by_id(g,first_read).callee_id==first,"A duplicate-name draft keeps the original Store identity")
    _,draft_d:=e.generate(&p,root); testing.expect(t,len(draft_d)>0,"Two connected Store declarations with the same name cannot generate")
    testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err==""); p=loaded; g=e.graph_by_id(&p,gid)
    testing.expect(t,e.record_variable_name(g,first,"third")=="")
    testing.expect(t,e.node_by_id(g,first_read).name=="third" && e.node_by_id(g,first_read).callee_id==first,"Correcting a saved collision draft recovers every original use")
    testing.expect(t,e.node_by_id(g,second).name=="second" && e.node_by_id(g,second_read).name=="second" && e.node_by_id(g,second_read).callee_id==second,"The existing Store and its explicitly selected Read remain independent")
    _=os.write_entire_file(e.join_path(root,"helpers.odin"),"package main\nimport \"core:fmt\"\nreport :: proc(value:i32) { fmt.printf(\"collision-flow: %d\\n\",value) }\n")
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.contains(strings.to_string(job.output),"collision-flow: 1\ncollision-flow: 1\ncollision-flow: 2"),"Recovering a collision draft preserves the values of both Stores")
}

@test
variable_store_rename_respects_before_definition_and_rewired_shadow_ambiguity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    params:=[]e.Parameter{{name="value",type_name="i32"}}
    early_read:=variable_test_read(&p,g,g.root_scope,"future"); later_read:=variable_test_read(&p,g,g.root_scope,"future")
    early:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil); later:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    store:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,store).name="future"; variable_test_default(t,g,store,"4")
    for pair in ([][2]e.Id{{entry,early},{early,store},{store,later}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    testing.expect(t,e.connect_value(&p,g,early_read,0,early,0)==""); testing.expect(t,e.connect_value(&p,g,later_read,0,later,0)=="")
    testing.expect(t,e.record_variable_name(g,store,"later_value")=="")
    testing.expect(t,e.node_by_id(g,early_read).name=="future" && e.node_by_id(g,early_read).callee_id==0,"A Read executed before a declaration does not bind to that later Store")
    testing.expect(t,e.node_by_id(g,later_read).name=="later_value" && e.node_by_id(g,later_read).callee_id==store,"A Read after the declaration follows the Store rename")
    _,d:=e.generate(&p,test_root(t,"variable-before-definition")); testing.expect(t,len(d)>0,"The unresolved early Read remains a generation error")

    shadow_gid:=e.create_graph(&p,"shadow",".","shadow"); g=e.graph_by_id(&p,shadow_gid); entry=e.scope_by_id(g,g.root_scope).entry
    outer:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,outer).name="value"; variable_test_default(t,g,outer,"1")
    shared:=variable_test_read(&p,g,g.root_scope,"value"); before:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,"true"); body:=e.node_by_id(g,branch).body_scope
    inner:=e.create_node(&p,g,.Variable,body,{}); e.node_by_id(g,inner).name="value"; variable_test_default(t,g,inner,"2")
    inside:=e.create_call(&p,g,body,{},0,"report",params,nil)
    for pair in ([][2]e.Id{{entry,outer},{outer,before},{before,branch},{e.scope_by_id(g,body).entry,inner},{inner,inside}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    testing.expect(t,e.connect_value(&p,g,shared,0,before,0)==""); testing.expect(t,e.record_variable_name(g,shared,"value")==""); testing.expect(t,e.node_by_id(g,shared).callee_id==outer)
    testing.expect(t,e.connect_value(&p,g,shared,0,inside,0)=="")
    duplicate:=e.create_node(&p,g,.Variable,g.root_scope,{}); e.node_by_id(g,duplicate).name="value"
    testing.expect(t,e.record_variable_name(g,outer,"outer_value")=="")
    testing.expect(t,e.node_by_id(g,shared).name=="value","A previously bound Read rewired across real shadows remains ambiguous, even during a same-scope name collision")
    testing.expect(t,e.node_by_id(g,inner).name=="value" && e.node_by_id(g,duplicate).name=="value","Renaming the outer Store does not rename either independent declaration")
}
