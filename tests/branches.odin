package acceptance

import "core:mem"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

branch_test_socket :: proc(n:^e.Node,id:e.Id,output:=false) -> ^e.Socket { return e.socket_by_id(n,id,output) }
branch_test_visible_forest :: proc(t:^testing.T,g:^e.Graph) {
    for &a,i in g.nodes {
        if a.kind==.Frame || !e.flow_node_visible(g,&a) || !e.flow_scope_visible(g,a.scope,g.root_scope) { continue }
        for &b,j in g.nodes {
            if j<=i || b.kind==.Frame || !e.flow_node_visible(g,&b) || !e.flow_scope_visible(g,b.scope,g.root_scope) { continue }
            separated:=a.position[0]+e.flow_node_width(g,&a)<=b.position[0] || b.position[0]+e.flow_node_width(g,&b)<=a.position[0] || a.position[1]+e.flow_display_node_height(g,&a)<=b.position[1] || b.position[1]+e.flow_display_node_height(g,&b)<=a.position[1]
            testing.expectf(t,separated,"Visible branch cards %s (%d at %v) and %s (%d at %v) retain separate lanes",a.name,a.id,a.position,b.name,b.id,b.position)
        }
    }
}

@test
branches_hide_internal_entries_and_preserve_direct_arm_positions :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    root_entry:=e.scope_by_id(g,g.root_scope).entry; root_position:=e.node_by_id(g,root_entry).position
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{0,0}); n:=e.node_by_id(g,branch)
    for arm in n.branch_arms {
        entry:=e.node_by_id(g,e.scope_by_id(g,arm.scope).entry)
        testing.expect(t,e.hidden_scope_entry(g,entry) && !e.flow_node_visible(g,entry),"Branch scope entries remain internal and have no visible card")
    }
    branch_test_visible_forest(t,g)
    for _ in 0..<2 { _,err:=e.add_branch_elif(&p,g,branch); testing.expect(t,err=="") }; branch_test_visible_forest(t,g)
    offset_branch:=e.create_node(&p,g,.Branch,g.root_scope,{800,150}); n=e.node_by_id(g,offset_branch)
    testing.expect(t,n.position==e.Vec2{800,150} && e.node_by_id(g,root_entry).position==root_position,"Creating an offset branch preserves its requested position and the existing root entry")
    for arm in n.branch_arms { entry:=e.node_by_id(g,e.scope_by_id(g,arm.scope).entry); testing.expect(t,!e.flow_node_visible(g,entry),"Offset branches also hide internal entries") }
    branch_test_visible_forest(t,g)
    first_scope:=n.body_scope; first_entry:=e.scope_by_id(g,first_scope).entry; first_position:=e.node_by_id(g,first_entry).position
    declaration:=e.create_node(&p,g,.Declare,first_scope,first_position+e.Vec2{e.flow_layout_width(g)+80,0}); declaration_position:=e.node_by_id(g,declaration).position
    testing.expect(t,e.connect_exec(&p,g,first_entry,declaration)=="")
    _,error:=e.add_branch_elif(&p,g,offset_branch); testing.expect(t,error=="")
    testing.expect(t,e.node_by_id(g,first_entry).position==first_position && e.node_by_id(g,declaration).position==declaration_position,"Adding a clause keeps a populated existing branch tree in place")
    branch_test_visible_forest(t,g)
}

@test
branches_arranging_collapsed_forests_reserves_all_lanes_and_is_deterministic :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    first:=e.create_node(&p,g,.Branch,g.root_scope,{0,0}); second:=e.create_node(&p,g,.Branch,g.root_scope,{800,150})
    for _ in 0..<2 { _,err:=e.add_branch_elif(&p,g,first); testing.expect(t,err=="") }; _,err:=e.add_branch_elif(&p,g,second); testing.expect(t,err=="")
    e.node_by_id(g,first).collapsed=true; e.layout_graph_left_to_right(g,e.flow_layout_width(g)); e.node_by_id(g,first).collapsed=false
    branch_test_visible_forest(t,g)
    for id in ([]e.Id{first,second}) { n:=e.node_by_id(g,id); for arm in n.branch_arms { entry:=e.node_by_id(g,e.scope_by_id(g,arm.scope).entry); testing.expect(t,!e.flow_node_visible(g,entry),"Expanding a selector never reveals an internal entry card") } }
    expected:=make(map[e.Id]e.Vec2); for node in g.nodes { expected[node.id]=node.position }
    for i in 0..<len(g.nodes)/2 { j:=len(g.nodes)-1-i; g.nodes[i],g.nodes[j]=g.nodes[j],g.nodes[i] }
    for i in 0..<len(g.links)/2 { j:=len(g.links)-1-i; g.links[i],g.links[j]=g.links[j],g.links[i] }
    for &node in g.nodes { node.position={1234,-999} }; e.layout_graph_left_to_right(g,e.flow_layout_width(g))
    for &node in g.nodes { if e.flow_node_visible(g,&node) { testing.expectf(t,node.position==expected[node.id],"Branch forest card %s keeps its layout after node/link reordering",node.name) } }
    branch_test_visible_forest(t,g)
}
branch_test_return :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,scope:e.Id,value:string) -> e.Id {
    id:=e.create_node(p,g,.Return,scope,{})
    testing.expect(t,e.connect_value(p,g,lit(p,g,scope,value),0,id,0)=="")
    testing.expect(t,e.connect_exec(p,g,e.scope_by_id(g,scope).entry,id)=="")
    return id
}
branch_test_chooser :: proc(t:^testing.T,p:^e.Project,name:string,include_else:=true) -> e.Id {
    gid:=e.create_graph(p,name,".","main"); g:=e.graph_by_id(p,gid)
    for param in ([]e.Parameter{{name="a",type_name="bool"},{name="b",type_name="bool"},{name="c",type_name="bool"}}) { append(&g.params,param) }
    append(&g.results,e.Parameter{name="value",type_name="i32"}); e.sync_signature(p,gid)
    entry:=e.scope_by_id(g,g.root_scope).entry; branch:=e.create_node(p,g,.Branch,g.root_scope,{})
    for _ in 0..<2 { _,err:=e.add_branch_elif(p,g,branch); testing.expect(t,err=="") }
    testing.expect(t,e.connect_exec(p,g,entry,branch)=="")
    for arm,index in e.node_by_id(g,branch).branch_arms {
        if arm.condition_socket!=0 {
            input:=branch_test_socket(e.node_by_id(g,branch),arm.condition_socket)
            entry_node:=e.node_by_id(g,entry); value_index:=0; output:e.Id
            for socket in entry_node.outputs { if socket.kind==.Value { if value_index==index { output=socket.id }; value_index+=1 } }
            testing.expect(t,input!=nil && e.connect(p,g,entry,output,branch,arm.condition_socket)=="")
        }
        _=branch_test_return(t,p,g,arm.scope,fmt.aprintf("%d",index+1))
    }
    if !include_else {
        // Remove the empty Else first: occupied bodies deliberately cannot be removed.
        arm:=e.node_by_id(g,branch).branch_arms[3]
        for i:=len(g.nodes)-1;i>=0;i-=1 { n:=g.nodes[i]; if n.scope==arm.scope && n.kind!=.Entry { e.delete_node(g,n.id) } }
        testing.expect(t,e.set_branch_else(p,g,branch,false)=="")
    }
    after:=e.create_node(p,g,.Return,g.root_scope,{}); testing.expect(t,e.connect_value(p,g,lit(p,g,g.root_scope,"99"),0,after,0)=="")
    testing.expect(t,e.connect_exec(p,g,branch,after)=="")
    return gid
}

@test
branches_compile_first_match_multiple_elseifs_and_continuation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"branches-runtime"); p:=e.new_project()
    choose:=branch_test_chooser(t,&p,"choose"); without_else:=branch_test_chooser(t,&p,"without_else",false)
    main:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,main); predecessor:=e.scope_by_id(g,g.root_scope).entry
    values:=[][3]string{{"true","true","true"},{"false","true","true"},{"false","false","true"},{"false","false","false"},{"false","false","false"}}
    for item,index in values {
        target:=e.graph_by_id(&p,choose); if index==4 { target=e.graph_by_id(&p,without_else) }
        call:=e.create_call(&p,g,g.root_scope,{},target.id,target.name,target.params[:],target.results[:])
        for socket,i in e.node_by_id(g,call).inputs { if socket.kind!=.Value { continue }; testing.expect(t,e.set_input_default(g,call,socket.id,item[i-1])=="") }
        report:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        testing.expect(t,e.connect_exec(&p,g,predecessor,call)==""); testing.expect(t,e.connect_exec(&p,g,call,report)==""); testing.expect(t,e.connect_value(&p,g,call,0,report,0)==""); predecessor=report
    }
    testing.expect(t,os.write_entire_file(e.join_path(root,"helpers.odin"),"package main\nimport \"core:fmt\"\nreport :: proc(value:i32) { fmt.printf(\"branch-result: %d\\n\",value) }\n")==nil)
    files,d:=e.generate(&p,root); for diagnostic in d { testing.expectf(t,false,"%s",diagnostic.message) }; if len(d)>0 { return }
    testing.expect(t,strings.contains(files[0].content,"else if"),"Multiple clauses generate ordered native conditions")
    testing.expect(t,e.write_generated(root,&p,files[:])==""); job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output))
    testing.expect(t,strings.contains(strings.to_string(job.output),"branch-result: 1\nbranch-result: 2\nbranch-result: 3\nbranch-result: 4\nbranch-result: 99"),"Only the first true arm executes, Else handles no match, and no-Else flows into then")
}

@test
branches_own_typed_conditions_visible_exec_arms_and_safe_scopes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); original:=e.node_by_id(g,branch); first_condition:=original.branch_arms[0].condition_socket; first_output:=original.branch_arms[0].output_socket
    added,err:=e.add_branch_elif(&p,g,branch); testing.expect(t,err==""); n:=e.node_by_id(g,branch)
    testing.expect(t,len(n.branch_arms)==3 && n.body_scope==n.branch_arms[0].scope && n.else_scope==n.branch_arms[2].scope)
    testing.expect(t,n.branch_arms[0].condition_socket==first_condition && n.branch_arms[0].output_socket==first_output && len(n.outputs)==len(n.branch_arms),"Adding a clause preserves arm sockets without a top Then output")
    for arm in n.branch_arms {
        entry:=e.node_by_id(g,e.scope_by_id(g,arm.scope).entry); out:=branch_test_socket(n,arm.output_socket,true)
        testing.expect(t,out!=nil && out.kind==.Execution && e.hidden_scope_entry(g,entry))
        testing.expect(t,e.branch_arm_start(g,n,e.branch_arm_for_scope(n,arm.scope))==0,"New arm has no visible Entry route")
        if arm.condition_socket!=0 { condition:=branch_test_socket(n,arm.condition_socket); testing.expect(t,condition!=nil && condition.type_name=="bool") }
    }
    condition:=branch_test_socket(n,n.branch_arms[1].condition_socket); testing.expect(t,condition.has_default && condition.default_value=="false","A newly added clause starts with a valid editable false condition")
    outside:=e.create_node(&p,g,.Assign,g.root_scope,{}); local:=lit(&p,g,added,"5")
    testing.expect(t,e.connect_value(&p,g,local,0,outside,0)!="","An arm-local value cannot escape into the continuation")
    other:=e.create_node(&p,g,.Declare,n.body_scope,{})
    testing.expect(t,e.connect(&p,g,branch,n.branch_arms[1].output_socket,other,e.node_by_id(g,other).inputs[0].id)!="","An arm cannot be redirected into its sibling's scope")
    testing.expect(t,e.remove_branch_elif(g,branch,1)!="","Removing a nonempty arm is rejected")
    e.delete_node(g,local); testing.expect(t,e.remove_branch_elif(g,branch,1)=="")
    n=e.node_by_id(g,branch); testing.expect(t,len(n.branch_arms)==2 && n.branch_arms[0].condition_socket==first_condition && n.branch_arms[0].output_socket==first_output)
    g.read_only=true; count:=len(g.nodes); _,err=e.add_branch_elif(&p,g,branch); testing.expect(t,err!="" && len(g.nodes)==count,"Source branch structure remains read-only")
}

@test
branches_duplicate_delete_and_history_keep_arm_ownership_and_wires :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"branches-history"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); scope,err:=e.add_branch_elif(&p,g,branch); testing.expect(t,err=="")
    declare:=e.create_node(&p,g,.Declare,scope,{}); e.node_by_id(g,declare).name="local"; testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,scope).entry,declare)=="")
    history:e.History; e.checkpoint(&history,&p); copies:=e.duplicate_nodes(&p,g,[]e.Id{branch}); testing.expect(t,len(copies)==1); if len(copies)!=1 { return }
    copied:=e.node_by_id(g,copies[0]); original:=e.node_by_id(g,branch)
    testing.expect(t,len(copied.branch_arms)==len(original.branch_arms),"Duplicating a branch includes every elseif body")
    for arm,index in copied.branch_arms {
        testing.expect(t,arm.scope!=original.branch_arms[index].scope && arm.output_socket!=original.branch_arms[index].output_socket)
        entry:=e.scope_by_id(g,arm.scope); testing.expect(t,entry.owner==copied.id && entry.parent==g.root_scope)
        start:=e.branch_arm_start(g,copied,index); if index==1 { testing.expect(t,start!=0 && e.node_by_id(g,start).scope==arm.scope,"Duplicated populated arm wires target its copied statement") } else { testing.expect(t,start==0,"Duplicated empty arms have no artificial Entry route") }
    }
    testing.expect(t,len(e.validate_graph(g))==0)
    testing.expect(t,e.save_project(root,&p)==""); loaded,load_error:=e.load_project(root); testing.expect(t,load_error==""); saved:=e.graph_by_id(&loaded,gid)
    testing.expect(t,len(saved.links)==len(g.links) && len(e.node_by_id(saved,copies[0]).branch_arms)==3,"Save/load preserves all arm wires without adding duplicates")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,copies[0])==nil && e.node_by_id(g,declare)!=nil)
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); copied=e.node_by_id(g,copies[0]); copied_scope:=copied.branch_arms[1].scope
    e.delete_node(g,copies[0]); testing.expect(t,e.scope_by_id(g,copied_scope)==nil && e.node_by_id(g,declare)!=nil,"Deleting a copied branch removes its complete owned tree while preserving the original")
    for node in g.nodes { testing.expect(t,node.scope!=copied_scope) }; testing.expect(t,len(e.validate_graph(g))==0)
}

@test
branches_source_elseifs_preserve_lazy_conditions_and_typed_statement_trees :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"branches-source")
    source:="package branch_source\nprobe :: proc(value:i32)->bool { return value>0 }\nreport :: proc(value:i32) {}\nmain :: proc() {\n if probe(1) { report(1) } else if ready:=probe(2); ready { report(2) } else if probe(3) { report(3) } else { report(4) }\n}\n"
    path:=e.join_path(root,"main.odin"); testing.expect(t,os.write_entire_file(path,source)==nil); config:=e.Config{target="windows_amd64"}; catalog:=e.build_catalog(root,&config)
    entry:=dataflow_fixture_entry(&catalog,"main"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&catalog)
    count:=0; branch:^e.Node; for &node in g.nodes { if node.kind==.Branch { branch=&node; count+=1 }; testing.expect(t,node.kind!=.Source,"Supported if/elseif bodies contain typed statement nodes") }
    testing.expect(t,count==1 && branch!=nil && len(branch.branch_arms)==4,"A complete if/elseif/elseif/else chain becomes one standard Branch")
    if branch==nil || len(branch.branch_arms)!=4 { return }
    for arm,index in branch.branch_arms {
        scope:=e.scope_by_id(&g,arm.scope); testing.expect(t,scope!=nil && scope.owner==branch.id)
        body_call:=false; for node in g.nodes { if node.kind==.Call && node.name=="report" && node.scope==arm.scope { body_call=true } }; testing.expect(t,body_call,"Each visible branch owns its appropriate statement tree")
        if index>0 && arm.condition_socket!=0 {
            testing.expect(t,arm.condition_scope!=0 && arm.condition_scope!=g.root_scope,"An elseif condition has its own lazily entered evaluation scope")
            condition_call:=false; for node in g.nodes { if node.kind==.Call && node.name=="probe" && node.scope==arm.condition_scope { condition_call=true } }; testing.expect(t,condition_call,"Elseif condition calls execute only when earlier clauses do not match")
        }
    }
    init_store:=false; for node in g.nodes { if node.kind==.Variable && node.name=="ready" { init_store=node.scope==branch.branch_arms[1].condition_scope } }; testing.expect(t,init_store,"Elseif initializer remains with its lazily evaluated condition")
    branch_test_visible_forest(t,&g)
    after,_:=os.read_entire_file(path,context.allocator); testing.expect(t,string(after)==source,"Catalog/projection leave source unchanged")
}
