package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
branches_direct_assignment_empty_else_and_nested_tail_share_one_join :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    initial:=store_test_named(&p,g,g.root_scope,.Variable,"value","i32"); variable_test_default(t,g,initial,"0")
    outer:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,outer,"true"); outer_scope:=e.node_by_id(g,outer).body_scope
    inner:=e.create_node(&p,g,.Branch,outer_scope,{}); variable_test_default(t,g,inner,"false")
    for scope,index in ([2]e.Id{e.node_by_id(g,inner).body_scope,e.node_by_id(g,inner).else_scope}) {
        write:=store_test_named(&p,g,scope,.Assign,"value","i32"); variable_test_default(t,g,write,index==0 ? "11" : "22")
        testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,scope).entry,write)=="")
    }
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,outer_scope).entry,inner)=="")
    after:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    read:=store_test_named(&p,g,g.root_scope,.Read,"value","i32"); testing.expect(t,e.connect_value(&p,g,read,0,after,0)=="")
    store_test_chain(t,&p,g,[]e.Id{entry,initial,outer,after})
    testing.expect(t,e.node_by_id(g,outer).join_node==after && e.node_by_id(g,inner).join_node==after,"Nested tail branches inherit the enclosing ancestor continuation")
    testing.expect(t,e.branch_arm_start(g,e.node_by_id(g,outer),1)==after,"Empty Else connects directly to the shared call")
    input:=e.node_by_id(g,after).inputs[0].id; count:=0; for link in g.links { if link.to_node==after && link.to_socket==input { count+=1 } }
    testing.expect(t,count==3 && e.execution_join_input_valid(g,after,input),"Three mutually exclusive exits share the same visible exec input")
    testing.expect(t,len(e.validate_graph(g))==0)
    store_test_run(t,&p,test_root(t,"branch-nested-join"),"package main\nimport \"core:fmt\"\nreport :: proc(value:i32) { fmt.printf(\"nested-join: %d\\n\",value) }\n","nested-join: 22")
}

@test
branches_fresh_node_rehomes_and_return_path_does_not_rejoin :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); n:=e.node_by_id(g,branch); scope:=n.body_scope; output:=n.branch_arms[0].output_socket
    fresh:=store_test_named(&p,g,g.root_scope,.Assign,"value","i32"); variable_test_default(t,g,fresh,"0")
    testing.expect(t,e.connect(&p,g,branch,output,fresh,e.node_by_id(g,fresh).inputs[0].id)=="" && e.node_by_id(g,fresh).scope==scope,"Wiring a fresh Store from True gives it that arm's lexical scope")
    returned:=e.create_node(&p,g,.Return,scope,{}); testing.expect(t,e.connect_exec(&p,g,fresh,returned)=="")
    after:=e.create_node(&p,g,.Return,g.root_scope,{}); testing.expect(t,e.branch_set_join(&p,g,branch,after)=="")
    testing.expect(t,e.execution_next(g,returned)==0 && e.branch_arm_start(g,e.node_by_id(g,branch),1)==after,"Return terminates its path while the empty Else bypasses to the continuation")
    outsider:=e.create_call(&p,g,g.root_scope,{},0,"report",nil,nil)
    testing.expect(t,e.connect_exec(&p,g,outsider,after)!="","An unrelated execution path cannot share a branch join input")
}

@test
branches_false_bypass_keeps_fresh_continuation_in_enclosing_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    initial:=store_test_named(&p,g,g.root_scope,.Variable,"value","i32"); variable_test_default(t,g,initial,"0")
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,"false")
    testing.expect(t,e.set_branch_else(&p,g,branch,false)=="")
    n:=e.node_by_id(g,branch); body:=n.body_scope; bypass:=n.branch_arms[len(n.branch_arms)-1].output_socket
    testing.expect(t,n.branch_arms[len(n.branch_arms)-1].scope==0,"False bypass has no owned Else scope")
    write:=store_test_named(&p,g,body,.Assign,"value","i32"); variable_test_default(t,g,write,"1")
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,body).entry,write)=="")
    joined:=store_test_named(&p,g,g.root_scope,.Assign,"value","i32"); variable_test_default(t,g,joined,"2")
    testing.expect(t,e.connect(&p,g,branch,bypass,joined,e.node_by_id(g,joined).inputs[0].id)=="","False may connect to a fresh enclosing continuation")
    n=e.node_by_id(g,branch)
    testing.expect(t,e.node_by_id(g,joined).scope==g.root_scope && n.join_node==joined,"False bypass preserves enclosing scope and establishes the shared continuation")
    testing.expect(t,e.branch_arm_start(g,n,len(n.branch_arms)-1)==joined && e.execution_next(g,write)==joined,"True arm and False bypass both converge directly on the enclosing Store")
    store_test_chain(t,&p,g,[]e.Id{entry,initial,branch})
    testing.expect(t,len(e.validate_graph(g))==0,"Wiring False never creates an invalid scope-zero statement")
    _,diagnostics:=e.generate(&p,test_root(t,"branch-false-fresh-continuation")); testing.expect(t,len(diagnostics)==0,"Shared continuation remains executable")
}

@test
branches_true_store_else_direct_join_executes_once_and_roundtrips :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    for choice,index in ([2]string{"true","false"}) {
        p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
        initial:=store_test_named(&p,g,g.root_scope,.Variable,"data_root","string"); variable_test_default(t,g,initial,"cache")
        branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,choice)
        write:=store_test_named(&p,g,e.node_by_id(g,branch).body_scope,.Assign,"data_root","string"); variable_test_default(t,g,write,".")
        testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,e.node_by_id(g,branch).body_scope).entry,write)=="")
        joined:=e.create_call(&p,g,g.root_scope,{},0,"filepath_join",[]e.Parameter{{name="value",type_name="string"}},nil)
        read:=store_test_named(&p,g,g.root_scope,.Read,"data_root","string"); testing.expect(t,e.connect_value(&p,g,read,0,joined,0)=="")
        store_test_chain(t,&p,g,[]e.Id{entry,initial,branch,joined})
        n:=e.node_by_id(g,branch); testing.expect(t,len(n.outputs)==2 && n.outputs[0].name=="True" && n.outputs[1].name=="Else" && n.join_node==joined,"If / Else exposes exactly the two paths and no Then output")
        testing.expect(t,e.branch_arm_start(g,n,0)==write && e.execution_next(g,write)==joined && e.branch_arm_start(g,n,1)==joined,"True passes through Store while Else wires directly to filepath.join")
        count:=0; for link in g.links { if link.to_node==joined && link.to_socket==e.node_by_id(g,joined).inputs[0].id { count+=1 } }; testing.expect(t,count==2,"Both visible paths terminate at one shared input")
        restored:e.Project; testing.expect(t,e.restore(e.snapshot(&p),&restored)); g=e.graph_by_id(&restored,gid); testing.expect(t,len(e.validate_graph(g))==0 && e.node_by_id(g,branch).join_node==joined,"Restore preserves both reconverging paths")
        root:=test_root(t,index==0 ? "branch-direct-true" : "branch-direct-false")
        expected:="direct-join: ."; if index==1 { expected="direct-join: cache" }
        files:=store_test_run(t,&restored,root,"package main\nimport \"core:fmt\"\nfilepath_join :: proc(value:string) { fmt.printf(\"direct-join: %s\\n\",value) }\n",expected)
        calls:=0; for file in files { calls+=strings.count(file.content,"filepath_join(") }; testing.expect(t,calls==1,"Generated source contains the continuation exactly once")
    }
}
