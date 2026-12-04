package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

variable_declaration_pair :: proc(t:^testing.T,p:^e.Project,g:^e.Graph,mode,name_a,name_b,type_a,type_b:string) -> [2]e.Id {
    first:=store_test_named(p,g,g.root_scope,.Variable,name_a,type_a)
    testing.expect(t,e.record_store_mode(p,g,first,mode)=="")
    second,err:=e.add_store_assignment(p,g,first); testing.expectf(t,err=="","%s",err)
    testing.expect(t,e.record_variable_name(g,second,name_b)=="")
    testing.expect(t,e.record_store_type(g,second,type_b)=="")
    return {first,second}
}

@test
variable_declaration_modes_and_atomic_heterogeneous_assignments_execute_generated_source :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    zero:=variable_declaration_pair(t,&p,g,"zero","zero_a","zero_b","int","int")
    typed:=variable_declaration_pair(t,&p,g,":","left","right","int","int"); variable_test_default(t,g,typed[0],"2"); variable_test_default(t,g,typed[1],"7")
    inferred:=variable_declaration_pair(t,&p,g,":=","x","y","int","string"); variable_test_default(t,g,inferred[0],"9"); variable_test_default(t,g,inferred[1],"hi")
    swap:=variable_declaration_pair(t,&p,g,"=","left","right","int","int")
    read_left:=store_test_named(&p,g,g.root_scope,.Read,"left","int"); read_right:=store_test_named(&p,g,g.root_scope,.Read,"right","int")
    testing.expect(t,e.connect_value(&p,g,read_right,0,swap[0],0)==""); testing.expect(t,e.connect_value(&p,g,read_left,0,swap[1],0)=="")
    update:=variable_declaration_pair(t,&p,g,"=","y","x","string","int"); variable_test_default(t,g,update[0],"bye"); variable_test_default(t,g,update[1],"5")
    params:=[]e.Parameter{{name="zero_a",type_name="int"},{name="zero_b",type_name="int"},{name="left",type_name="int"},{name="right",type_name="int"},{name="x",type_name="int"},{name="y",type_name="string"}}
    report:=e.create_call(&p,g,g.root_scope,{},0,"report",params,nil)
    for param,index in params { read:=store_test_named(&p,g,g.root_scope,.Read,param.name,param.type_name); testing.expect(t,e.connect_value(&p,g,read,0,report,index)=="") }
    for pair in ([][2]e.Id{{entry,zero[0]},{zero[1],typed[0]},{typed[1],inferred[0]},{inferred[1],swap[0]},{swap[1],update[0]},{update[1],report}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
    root:=test_root(t,"variable-declaration-modes"); files,d:=e.generate(&p,root); testing.expect(t,len(d)==0)
    testing.expect(t,len(files)==1); if len(files)!=1 { return }; text:=files[0].content
    for expected in ([]string{"zero_a, zero_b: int","left, right: int = ","x, y := ","left, right = right, left","y, x = "}) { testing.expectf(t,strings.contains(text,expected),"Generated source contains %q",expected) }
    testing.expect(t,!strings.contains(text,"vo_store_"),"Native tuples preserve simultaneous RHS semantics without temporary writes")
    for id in ([]e.Id{zero[0],zero[1],typed[0],typed[1],inferred[0],inferred[1],swap[0],swap[1],update[0],update[1]}) { mapped:=false; for mapping in files[0].mappings { if mapping.node==id { mapped=true } }; testing.expect(t,mapped,"Each tuple row has a compiler source mapping") }
    store_test_run(t,&p,root,"package main\nimport \"core:fmt\"\nreport :: proc(zero_a,zero_b,left,right,x:int,y:string) { fmt.printf(\"values: %d %d %d %d %d %s\\n\",zero_a,zero_b,left,right,x,y) }\n","values: 0 0 7 2 5 bye")
}

@test
variable_declaration_multi_result_and_mixed_typed_groups_execute_producer_once :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    for mode in ([]string{":=",":"}) {
        p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
        results:=[]e.Parameter{{name="count",type_name="int"},{name="label",type_name="string"}}
        produce:=e.create_call(&p,g,g.root_scope,{},0,"produce",nil,results)
        rows:=variable_declaration_pair(t,&p,g,mode,"count","label","int","string")
        testing.expect(t,e.connect_value(&p,g,produce,0,rows[0],0)==""); testing.expect(t,e.connect_value(&p,g,produce,1,rows[1],0)=="")
        report:=e.create_call(&p,g,g.root_scope,{},0,"report",results,nil)
        testing.expect(t,e.connect_value(&p,g,rows[0],0,report,0)==""); testing.expect(t,e.connect_value(&p,g,rows[1],0,report,1)=="")
        for pair in ([][2]e.Id{{e.scope_by_id(g,g.root_scope).entry,produce},{produce,rows[0]},{rows[1],report}}) { testing.expect(t,e.connect_exec(&p,g,pair[0],pair[1])=="") }
        store_test_run(t,&p,test_root(t,"variable-declaration-call"),"package main\nimport \"core:fmt\"\ncalls:int\nproduce :: proc() -> (int,string) { calls += 1; return 13, \"one call\" }\nreport :: proc(count:int,label:string) { fmt.printf(\"result: %d %s calls: %d\\n\",count,label,calls) }\n","result: 13 one call calls: 1")
    }
}

@test
variable_declaration_modes_rows_defaults_types_and_history_roundtrip :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    first:=store_test_named(&p,g,g.root_scope,.Variable,"local","i32"); variable_test_default(t,g,first,"12")
    after:=e.create_call(&p,g,g.root_scope,{},0,"after",nil,nil); store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,first,after})
    input,output:=store_test_input(g,first).id,store_test_output(g,first).id
    history:e.History; e.checkpoint(&history,&p)
    testing.expect(t,e.record_store_mode(&p,g,first,":=")=="")
    second,err:=e.add_store_assignment(&p,g,first); testing.expect(t,err=="")
    testing.expect(t,e.execution_next(g,first)==second && e.execution_next(g,second)==after,"Adding a row preserves the following statement")
    variable_test_default(t,g,second,"34")
    testing.expect(t,e.record_store_mode(&p,g,second,"zero")==""); testing.expect(t,e.node_by_id(g,first).kind==.Declare)
    root:=test_root(t,"variable-declaration-history"); testing.expect(t,e.save_project(root,&p)==""); loaded,load_error:=e.load_project(root); testing.expect(t,load_error=="")
    lg:=e.graph_by_id(&loaded,gid); testing.expect(t,e.record_store_mode(&loaded,lg,first,":=")=="")
    testing.expect(t,store_test_input(lg,first).id==input && store_test_input(lg,first).default_value=="12" && store_test_input(lg,first).has_default,"Reopening and leaving zero mode restores the initializer identity and text")
    testing.expect(t,store_test_output(lg,first).id==output,"Mode edits preserve value consumers' output identity")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,second)==nil && e.store_statement_mode(e.node_by_id(g,first))==":" && e.execution_next(g,first)==after,"Undo restores the original single typed statement and execution chain")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,second)!=nil && e.node_by_id(g,first).kind==.Declare)
    testing.expect(t,e.remove_store_assignment(&p,g,second)==""); testing.expect(t,e.execution_next(g,first)==after && e.node_by_id(g,first).assignment_group==0,"Removing a row reconnects the chain and returns the remaining row to a single statement")
    testing.expect(t,e.remove_store_assignment(&p,g,first)!="","The only row cannot be removed through tuple editing")
    testing.expect(t,e.record_store_mode(&p,g,first,":=")=="")
    read:=store_test_named(&p,g,g.root_scope,.Read,"local","i32"); assignment:=store_test_named(&p,g,g.root_scope,.Assign,"local","i32"); testing.expect(t,e.record_variable_name(g,read,"local")==""); testing.expect(t,e.record_variable_name(g,assignment,"local")=="")
    testing.expect(t,e.record_store_type(g,first,"i64")==""); testing.expect(t,e.node_by_id(g,read).type_name=="i64" && store_test_input(g,assignment).type_name=="i64","Type edits update bound Read and assignment rows")
    testing.expect(t,e.record_store_type(g,first,"i64; other: int")!=""); testing.expect(t,e.node_by_id(g,first).type_name=="i64; other: int","Invalid type drafts remain editable and visible")
    _,diagnostics:=e.generate(&p,root); testing.expect(t,len(diagnostics)>0)
    g.read_only=true; snapshot:=string(e.snapshot(&p)); testing.expect(t,e.record_store_mode(&p,g,first,"=")!="" && e.record_store_type(g,first,"int")!=""); _,err=e.add_store_assignment(&p,g,first); testing.expect(t,err!=""); testing.expect(t,e.remove_store_assignment(&p,g,first)!=""); testing.expect(t,string(e.snapshot(&p))==snapshot,"Source Store edit APIs leave read-only graphs unchanged")
}

@test
variable_declaration_rejects_undeclared_redeclared_mismatched_and_broken_groups :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    for scenario in 0..<7 {
        p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
        rows:=variable_declaration_pair(t,&p,g,":=","a","b","int","int"); variable_test_default(t,g,rows[0],"1"); variable_test_default(t,g,rows[1],"2")
        testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,rows[0])=="")
        switch scenario {
        case 0: testing.expect(t,e.record_store_mode(&p,g,rows[0],"=")=="")
        case 1: e.node_by_id(g,rows[1]).name="a"
        case 2: e.node_by_id(g,rows[1]).operation=":"
        case 3:
            branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); e.node_by_id(g,rows[1]).scope=e.node_by_id(g,branch).body_scope
        case 4:
            for &link in g.links { if link.from_node==rows[0] && link.to_node==rows[1] { link.broken=true } }
        case 5:
            interloper:=e.create_call(&p,g,g.root_scope,{},0,"interloper",nil,nil)
            for &link in g.links { if link.from_node==rows[0] && link.to_node==rows[1] { link.to_node=interloper; link.to_socket=e.node_by_id(g,interloper).inputs[0].id } }
            testing.expect(t,e.connect_exec(&p,g,interloper,rows[1])=="")
        case 6:
            // The second RHS cannot see a newly declared first tuple member.
            testing.expect(t,e.connect_value(&p,g,rows[0],0,rows[1],0)=="")
        }
        _,diagnostics:=e.generate(&p,test_root(t,"variable-declaration-invalid")); testing.expectf(t,len(diagnostics)>0,"Scenario %d must reject invalid Store semantics",scenario)
        if scenario==3 || scenario==4 || scenario==5 {
            before:=string(e.snapshot(&p)); testing.expect(t,e.record_store_mode(&p,g,rows[0],":")!=""); testing.expect(t,string(e.snapshot(&p))==before,"A mode edit cannot rewrite a malformed or reused tuple")
        }
    }
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    declaration:=store_test_named(&p,g,g.root_scope,.Variable,"a","int"); variable_test_default(t,g,declaration,"1")
    redeclaration:=store_test_named(&p,g,g.root_scope,.Variable,"a","int"); variable_test_default(t,g,redeclaration,"2"); testing.expect(t,e.record_store_mode(&p,g,redeclaration,":=")=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,declaration,redeclaration}); _,diagnostics:=e.generate(&p,test_root(t,"variable-declaration-redeclare")); testing.expect(t,len(diagnostics)>0,"An inferred declaration cannot redeclare a local in its own scope")
    testing.expect(t,e.record_store_mode(&p,g,redeclaration,"=")==""); testing.expect(t,e.record_store_type(g,redeclaration,"string")==""); variable_test_default(t,g,redeclaration,"bad"); _,diagnostics=e.generate(&p,test_root(t,"variable-assignment-type")); testing.expect(t,len(diagnostics)>0,"Assignment row type must match the bound variable")
}

@test
variable_declaration_parameter_locals_compile_immutable_parameters_and_connected_rows_are_rejected :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"update",".","main"); g:=e.graph_by_id(&p,gid)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="value",type_name="int"}); append(&g.results,e.Parameter{id=e.new_id(&p),name="result",type_name="int"}); e.sync_signature(&p,gid)
    local:=store_test_named(&p,g,g.root_scope,.Variable,"local","int"); testing.expect(t,e.connect_value(&p,g,e.scope_by_id(g,g.root_scope).entry,0,local,0)=="")
    update:=store_test_named(&p,g,g.root_scope,.Assign,"local","int"); variable_test_default(t,g,update,"4")
    ret:=e.create_node(&p,g,.Return,g.root_scope,{}); read:=store_test_named(&p,g,g.root_scope,.Read,"local","int"); testing.expect(t,e.connect_value(&p,g,read,0,ret,0)=="")
    store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,g.root_scope).entry,local,update,ret})
    store_test_run(t,&p,test_root(t,"variable-parameter-assignment"),"package main\nimport \"core:fmt\"\nmain :: proc() { fmt.printf(\"parameter: %d\\n\",update(99)) }\n","parameter: 4")
    testing.expect(t,e.record_variable_name(g,update,"value")=="")
    _,diagnostics:=e.generate(&p,test_root(t,"variable-parameter-immutable")); testing.expect(t,len(diagnostics)>0,"A procedure parameter is immutable")
    testing.expect(t,e.record_store_mode(&p,g,update,":=")=="")
    parameter_read:=store_test_named(&p,g,g.root_scope,.Read,"value","int"); testing.expect(t,e.connect_value(&p,g,parameter_read,0,update,0)=="")
    mutate_shadow:=store_test_named(&p,g,g.root_scope,.Assign,"value","int"); variable_test_default(t,g,mutate_shadow,"4")
    for &link in g.links { if link.from_node==update && link.to_node==ret { link.to_node=mutate_shadow; link.to_socket=e.node_by_id(g,mutate_shadow).inputs[0].id } }
    testing.expect(t,e.connect_exec(&p,g,mutate_shadow,ret)==""); testing.expect(t,e.record_variable_name(g,read,"value")=="")
    usage:=e.variable_name_usage(g)
    testing.expect(t,e.variable_reference_binding(&usage,e.node_by_id(g,parameter_read))==e.scope_by_id(g,g.root_scope).entry,"A parameter shadow's initializer reads the original immutable parameter")
    testing.expect(t,e.variable_reference_binding(&usage,e.node_by_id(g,read))==update,"A Read after the shadow resolves to the new mutable local")
    delete(usage.bindings); delete(usage.references); delete(usage.ambiguous); delete(usage.ambiguous_scope); delete(usage.expression_active); delete(usage.available); delete(usage.executed); delete(usage.done)
    store_test_run(t,&p,test_root(t,"variable-parameter-shadow"),"package main\nimport \"core:fmt\"\nmain :: proc() { fmt.printf(\"shadowed-parameter: %d\\n\",update(99)) }\n","shadowed-parameter: 4")
    rows:=variable_declaration_pair(t,&p,g,":=","other","another","int","int"); literal:=lit(&p,g,g.root_scope,"3","int"); testing.expect(t,e.connect_value(&p,g,literal,0,rows[0],0)=="")
    before:=string(e.snapshot(&p)); testing.expect(t,e.record_store_mode(&p,g,rows[0],"zero")!=""); testing.expect(t,string(e.snapshot(&p))==before,"Zero mode never silently discards connected initializers")
    consumer:=e.create_call(&p,g,g.root_scope,{},0,"consume",[]e.Parameter{{name="value",type_name="int"}},nil); testing.expect(t,e.connect_value(&p,g,rows[1],0,consumer,0)=="")
    before=string(e.snapshot(&p)); testing.expect(t,e.remove_store_assignment(&p,g,rows[1])!=""); testing.expect(t,string(e.snapshot(&p))==before,"Removing a row with value consumers leaves the graph unchanged")
}

@test
variable_declaration_remove_branch_continuation_header_preserves_execution_and_runs_once :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); previous:=e.scope_by_id(g,g.root_scope).entry
    for condition,index in ([]string{"true","false"}) {
        branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); variable_test_default(t,g,branch,condition)
        for scope in ([2]e.Id{e.node_by_id(g,branch).body_scope,e.node_by_id(g,branch).else_scope}) {
            tick:=e.create_call(&p,g,scope,{},0,"tick",nil,nil); testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,scope).entry,tick)=="")
        }
        name_a,name_b:="discard_a","retain_a"; if index==1 { name_a="discard_b"; name_b="retain_b" }
        rows:=variable_declaration_pair(t,&p,g,":=",name_a,name_b,"int","int"); variable_test_default(t,g,rows[0],"1"); variable_test_default(t,g,rows[1],"2")
        report:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="int"}},nil); testing.expect(t,e.connect_value(&p,g,rows[1],0,report,0)=="")
        testing.expect(t,e.connect_exec(&p,g,previous,branch)==""); testing.expect(t,e.connect_exec(&p,g,branch,rows[0])==""); testing.expect(t,e.connect_exec(&p,g,rows[1],report)=="")
        testing.expect(t,e.node_by_id(g,branch).join_node==rows[0])
        testing.expect(t,e.remove_store_assignment(&p,g,rows[0])=="")
        testing.expect(t,e.node_by_id(g,branch).join_node==rows[1],"Removing the first row retargets the branch's shared continuation identity")
        testing.expect(t,e.node_by_id(g,rows[1]).assignment_group==0 && e.execution_next(g,rows[1])==report)
        previous=report
    }
    store_test_run(t,&p,test_root(t,"variable-declaration-branch-header"),"package main\nimport \"core:fmt\"\nticks:int\ntick :: proc() { ticks += 1 }\nreport :: proc(value:int) { fmt.printf(\"branch-row: %d ticks: %d\\n\",value,ticks) }\n","branch-row: 2 ticks: 1\nbranch-row: 2 ticks: 2")
}
