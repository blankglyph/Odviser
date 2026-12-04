package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

store_test_execution :: proc(t:^testing.T,g:^e.Graph) {
    for &node in g.nodes {
        if !e.is_store_node(&node) { continue }
        inputs,outputs,values,results:=0,0,0,0
        for socket in node.inputs { if socket.kind==.Execution { inputs+=1 } else { values+=1 } }
        for socket in node.outputs { if socket.kind==.Execution { outputs+=1 } else { results+=1 } }
        testing.expect(t,inputs==1 && outputs==1 && values>=1 && results==1,"Store exposes execution and typed value sockets")
    }
}
store_test_input :: proc(g:^e.Graph,id:e.Id) -> ^e.Socket {
    n:=e.node_by_id(g,id); if n==nil { return nil }; for &socket in n.inputs { if socket.kind==.Value { return &socket } }; return nil
}
store_test_output :: proc(g:^e.Graph,id:e.Id) -> ^e.Socket {
    n:=e.node_by_id(g,id); if n==nil { return nil }; for &socket in n.outputs { if socket.kind==.Value { return &socket } }; return nil
}
store_test_named :: proc(p:^e.Project,g:^e.Graph,scope:e.Id,kind:e.Node_Kind,name,type_name:string) -> e.Id {
    id:=e.create_node(p,g,kind,scope,{},type_name); e.node_by_id(g,id).name=name; return id
}
store_test_chain :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,ids:[]e.Id) {
    for i in 1..<len(ids) { testing.expectf(t,e.connect_exec(p,g,ids[i-1],ids[i])=="","Connect execution %d -> %d",ids[i-1],ids[i]) }
}
store_test_run :: proc(t:^testing.T,p:^e.Project,root,helper,expected:string) -> []e.Generated_File {
    testing.expect(t,os.write_entire_file(e.join_path(root,"helpers.odin"),helper)==nil)
    files,diagnostics:=e.generate(p,root)
    for diagnostic in diagnostics { testing.expectf(t,false,"%s",diagnostic.message) }
    if len(diagnostics)>0 { return nil }
    testing.expect(t,e.write_generated(root,p,files[:])=="")
    job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    output:=strings.to_string(job.output)
    testing.expectf(t,job.exit_code==0,"%s",output)
    testing.expectf(t,strings.contains(output,expected),"Expected output %q in %s",expected,output)
    return files[:]
}

@test
store_execution_multi_results_keep_call_once_and_branch_reads :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    results:=[]e.Parameter{{name="directory",type_name="string"},{name="failed",type_name="bool"}}
    call:=e.create_call(&p,g,g.root_scope,{},0,"discover",nil,results)
    directory:=store_test_named(&p,g,g.root_scope,.Variable,"directory","string")
    failed:=store_test_named(&p,g,g.root_scope,.Variable,"failed","bool")
    testing.expect(t,e.connect_value(&p,g,call,0,directory,0)==""); testing.expect(t,e.connect_value(&p,g,call,1,failed,0)=="")
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{})
    condition:=store_test_named(&p,g,g.root_scope,.Read,"failed","bool"); testing.expect(t,e.connect_value(&p,g,condition,0,branch,0)=="")
    body:=e.node_by_id(g,branch).else_scope; params:=[]e.Parameter{{name="value",type_name="string"}}
    nested:=e.create_call(&p,g,body,{},0,"report",params,nil); read:=store_test_named(&p,g,body,.Read,"directory","string")
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,body).entry,nested)==""); testing.expect(t,e.connect_value(&p,g,read,0,nested,0)=="")
    after:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    testing.expect(t,e.connect_value(&p,g,directory,0,after,0)=="")
    store_test_chain(t,&p,g,[]e.Id{entry,call,directory,failed,branch,after}); store_test_execution(t,g)
    root:=test_root(t,"store-multi-result")
    helper:="package main\nimport \"core:fmt\"\ncalls: int\ndiscover :: proc() -> (string, bool) { calls += 1; fmt.printf(\"discover-count: %d\\n\",calls); return \"cache-root\", false }\nreport :: proc(value:string) { fmt.printf(\"stored-directory: %s\\n\",value) }\n"
    store_test_run(t,&p,root,helper,"discover-count: 1\nstored-directory: cache-root\nstored-directory: cache-root")
}

@test
store_execution_literal_writes_happen_between_consumers :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    initial:=store_test_named(&p,g,g.root_scope,.Variable,"value","i32"); variable_test_default(t,g,initial,"0")
    update:=store_test_named(&p,g,g.root_scope,.Assign,"value","i32"); variable_test_default(t,g,update,"1")
    params:=[]e.Parameter{{name="value",type_name="i32"}}
    before:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil); after:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    testing.expect(t,e.connect_value(&p,g,initial,0,before,0)==""); testing.expect(t,e.connect_value(&p,g,initial,0,after,0)=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,initial,before,update,after})
    store_test_run(t,&p,test_root(t,"store-literal-order"),"package main\nimport \"core:fmt\"\nreport :: proc(value:i32) { fmt.printf(\"value: %d\\n\",value) }\n","value: 0\nvalue: 1")
}

@test
store_folding_preserves_current_storage_and_original_call_result :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    call:=e.create_call(&p,g,g.root_scope,{},0,"produce",nil,[]e.Parameter{{name="value",type_name="i32"}})
    store:=store_test_named(&p,g,g.root_scope,.Variable,"value","i32")
    update:=store_test_named(&p,g,g.root_scope,.Assign,"value","i32"); variable_test_default(t,g,update,"11")
    report:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="stored",type_name="i32"},{name="original",type_name="i32"}},nil)
    testing.expect(t,e.connect_value(&p,g,call,0,store,0)=="")
    testing.expect(t,e.connect_value(&p,g,store,0,report,0)=="" && e.connect_value(&p,g,call,0,report,1)=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,call,store,update,report})
    testing.expect(t,e.folded_store_owner(g,store)==call && e.folded_store_owner(g,update)==0,"Only the immediate direct call-result write folds")
    root:=test_root(t,"store-fold-original")
    folded,folded_d:=e.generate(&p,root); testing.expect(t,len(folded_d)==0)
    e.node_by_id(g,call).stores_expanded=true
    expanded,expanded_d:=e.generate(&p,root); testing.expect(t,len(expanded_d)==0 && len(folded)==len(expanded))
    for file,index in folded { if index<len(expanded) { testing.expect(t,file.content==expanded[index].content,"Expansion preserves generated execution and bindings") } }
    store_test_run(t,&p,root,"package main\nimport \"core:fmt\"\ncalls: int\nproduce :: proc()->i32 { calls += 1; return 7 }\nreport :: proc(stored,original:i32) { fmt.printf(\"fold-values: %d %d calls: %d\\n\",stored,original,calls) }\n","fold-values: 11 7 calls: 1")
}

@test
store_execution_assignments_repeat_in_loops_and_selected_branch :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    total:=store_test_named(&p,g,g.root_scope,.Variable,"total","i32"); variable_test_default(t,g,total,"1")
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,"false")
    for body,index in ([2]e.Id{e.node_by_id(g,branch).body_scope,e.node_by_id(g,branch).else_scope}) {
        assignment:=store_test_named(&p,g,body,.Assign,"total","i32")
        value:="99"; if index==1 { value="5" }; variable_test_default(t,g,assignment,value)
        testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,body).entry,assignment)=="")
    }
    loop:=e.create_node(&p,g,.Range,g.root_scope,{})
    testing.expect(t,e.connect_value(&p,g,lit(&p,g,g.root_scope,"0"),0,loop,0)==""); testing.expect(t,e.connect_value(&p,g,lit(&p,g,g.root_scope,"3"),0,loop,1)=="")
    body:=e.node_by_id(g,loop).body_scope; read:=store_test_named(&p,g,body,.Read,"total","i32"); add:=e.create_node(&p,g,.Add,body,{})
    testing.expect(t,e.connect_value(&p,g,read,0,add,0)==""); testing.expect(t,e.connect_value(&p,g,loop,0,add,1)=="")
    assignment:=store_test_named(&p,g,body,.Assign,"total","i32"); testing.expect(t,e.connect_value(&p,g,add,0,assignment,0)=="")
    local:=store_test_named(&p,g,body,.Variable,"iteration","i32"); variable_test_default(t,g,local,"0")
    increment:=store_test_named(&p,g,body,.Assign,"iteration","i32"); e.node_by_id(g,increment).operation="+="; variable_test_default(t,g,increment,"1")
    params:=[]e.Parameter{{name="value",type_name="i32"},{name="iteration",type_name="i32"}}
    inside:=e.create_call(&p,g,body,{},0,"report",params,nil); current:=store_test_named(&p,g,body,.Read,"total","i32")
    testing.expect(t,e.connect_value(&p,g,current,0,inside,0)==""); testing.expect(t,e.connect_value(&p,g,local,0,inside,1)=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,body).entry,local,increment,assignment,inside})
    store_test_chain(t,&p,g,[]e.Id{entry,total,branch,loop})
    store_test_run(t,&p,test_root(t,"store-loop-branch"),"package main\nimport \"core:fmt\"\nreport :: proc(value,iteration:i32) { fmt.printf(\"total: %d iteration: %d\\n\",value,iteration) }\n","total: 5 iteration: 1\ntotal: 6 iteration: 1\ntotal: 8 iteration: 1")
}

@test
store_execution_rejects_unreachable_writes_and_future_call_results :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    results:=[]e.Parameter{{name="value",type_name="i32"}}
    missing:=e.create_call(&p,g,g.root_scope,{},0,"missing_execution",nil,results)
    store:=store_test_named(&p,g,g.root_scope,.Variable,"future","i32"); testing.expect(t,e.connect_value(&p,g,missing,0,store,0)=="")
    read:=store_test_named(&p,g,g.root_scope,.Read,"future","i32")
    params:=[]e.Parameter{{name="value",type_name="i32"}}; report:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,report)==""); testing.expect(t,e.connect_value(&p,g,read,0,report,0)=="")
    _,diagnostics:=e.generate(&p,test_root(t,"store-unreachable")); testing.expect(t,len(diagnostics)>0,"Detached initialized Store blocks generation")
    // Reconnect the executable path through Store, leaving its producer unexecuted.
    for i:=len(g.links)-1;i>=0;i-=1 { link:=g.links[i]; if link.to_node==report && e.socket_by_id(e.node_by_id(g,report),link.to_socket,false).kind==.Execution { ordered_remove(&g.links,i) } }
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,store,report})
    _,diagnostics=e.generate(&p,test_root(t,"store-future-result")); unavailable:=false
    for diagnostic in diagnostics { unavailable=unavailable || strings.contains(diagnostic.message,"before its execution") }; testing.expect(t,unavailable)
}

@test
store_execution_multi_assignment_captures_rhs_before_writing :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    a:=store_test_named(&p,g,g.root_scope,.Variable,"a","i32"); variable_test_default(t,g,a,"1")
    b:=store_test_named(&p,g,g.root_scope,.Variable,"b","i32"); variable_test_default(t,g,b,"2")
    set_a:=store_test_named(&p,g,g.root_scope,.Assign,"a","i32"); set_b:=store_test_named(&p,g,g.root_scope,.Assign,"b","i32")
    group:=e.new_id(&p); e.node_by_id(g,set_a).assignment_group=group; e.node_by_id(g,set_b).assignment_group=group
    old_a:=store_test_named(&p,g,g.root_scope,.Read,"a","i32"); old_b:=store_test_named(&p,g,g.root_scope,.Read,"b","i32")
    testing.expect(t,e.connect_value(&p,g,old_b,0,set_a,0)==""); testing.expect(t,e.connect_value(&p,g,old_a,0,set_b,0)=="")
    params:=[]e.Parameter{{name="a",type_name="i32"},{name="b",type_name="i32"}}; report:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    testing.expect(t,e.connect_value(&p,g,old_a,0,report,0)==""); testing.expect(t,e.connect_value(&p,g,old_b,0,report,1)=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,a,b,set_a,set_b,report})
    store_test_run(t,&p,test_root(t,"store-tuple-swap"),"package main\nimport \"core:fmt\"\nreport :: proc(a,b:i32) { fmt.printf(\"swap: %d %d\\n\",a,b) }\n","swap: 2 1")
}
