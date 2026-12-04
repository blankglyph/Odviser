package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

direct_parameter_input_socket :: proc(g:^e.Graph,name:string) -> e.Id {
    root:=e.scope_by_id(g,g.root_scope); if root==nil { return 0 }
    for socket in e.node_by_id(g,root.entry).outputs { if socket.kind==.Value && socket.name==name { return socket.id } }; return 0
}

direct_parameter_inputs_project :: proc(t:^testing.T) -> e.Project {
    p:=e.new_project(); gid:=e.create_graph(&p,"integrate",".","main"); g:=e.graph_by_id(&p,gid)
    for parameter in ([]e.Parameter{{name="seed",type_name="int"},{name="offset",type_name="int"},{name="label",type_name="string"},{name="gate",type_name="bool"}}) { item:=parameter; item.id=e.new_id(&p); append(&g.params,item) }
    for result in ([]e.Parameter{{name="total",type_name="int"},{name="original",type_name="int"},{name="label",type_name="string"},{name="gate",type_name="bool"}}) { item:=result; item.id=e.new_id(&p); append(&g.results,item) }
    e.sync_signature(&p,gid); entry:=e.scope_by_id(g,g.root_scope).entry
    total:=store_test_named(&p,g,g.root_scope,.Variable,"total","int"); testing.expect(t,e.connect_value(&p,g,entry,0,total,0)=="")
    sum:=e.create_node(&p,g,.Add,g.root_scope,{},"int"); difference:=e.create_node(&p,g,.Subtract,g.root_scope,{},"int")
    for operation in ([2]e.Id{sum,difference}) { testing.expect(t,e.connect_value(&p,g,entry,0,operation,0)==""); testing.expect(t,e.connect_value(&p,g,entry,1,operation,1)=="") }
    observe:=e.create_call(&p,g,g.root_scope,{},0,"observe",[]e.Parameter{{name="sum",type_name="int"},{name="difference",type_name="int"},{name="label",type_name="string"},{name="gate",type_name="bool"}},nil)
    testing.expect(t,e.connect_value(&p,g,sum,0,observe,0)==""); testing.expect(t,e.connect_value(&p,g,difference,0,observe,1)==""); testing.expect(t,e.connect_value(&p,g,entry,2,observe,2)==""); testing.expect(t,e.connect_value(&p,g,entry,3,observe,3)=="")
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); testing.expect(t,e.connect_value(&p,g,entry,3,branch,0)=="")
    for scope,index in ([2]e.Id{e.node_by_id(g,branch).body_scope,e.node_by_id(g,branch).else_scope}) {
        kind:=e.Node_Kind.Add; if index==1 { kind=.Subtract }
        adjust:=e.create_node(&p,g,kind,scope,{},"int"); local:=store_test_named(&p,g,scope,.Read,"total","int"); assignment:=store_test_named(&p,g,scope,.Assign,"total","int")
        testing.expect(t,e.connect_value(&p,g,local,0,adjust,0)==""); testing.expect(t,e.connect_value(&p,g,entry,1,adjust,1)==""); testing.expect(t,e.connect_value(&p,g,adjust,0,assignment,0)==""); testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,scope).entry,assignment)=="")
    }
    loop:=e.create_node(&p,g,.Range,g.root_scope,{},"int"); variable_test_default(t,g,loop,"0"); testing.expect(t,e.connect_value(&p,g,entry,1,loop,1)=="")
    body:=e.node_by_id(g,loop).body_scope; add:=e.create_node(&p,g,.Add,body,{},"int"); local:=store_test_named(&p,g,body,.Read,"total","int"); assignment:=store_test_named(&p,g,body,.Assign,"total","int")
    testing.expect(t,e.connect_value(&p,g,local,0,add,0)==""); testing.expect(t,e.connect_value(&p,g,entry,0,add,1)==""); testing.expect(t,e.connect_value(&p,g,add,0,assignment,0)=="")
    probe:=e.create_call(&p,g,body,{},0,"probe",[]e.Parameter{{name="label",type_name="string"},{name="seed",type_name="int"}},nil)
    testing.expect(t,e.connect_value(&p,g,entry,2,probe,0)==""); testing.expect(t,e.connect_value(&p,g,entry,0,probe,1)==""); store_test_chain(t,&p,g,[]e.Id{e.scope_by_id(g,body).entry,assignment,probe})
    ret:=e.create_node(&p,g,.Return,g.root_scope,{}); result:=store_test_named(&p,g,g.root_scope,.Read,"total","int")
    testing.expect(t,e.connect_value(&p,g,result,0,ret,0)==""); testing.expect(t,e.connect_value(&p,g,entry,0,ret,1)==""); testing.expect(t,e.connect_value(&p,g,entry,2,ret,2)==""); testing.expect(t,e.connect_value(&p,g,entry,3,ret,3)=="")
    store_test_chain(t,&p,g,[]e.Id{entry,total,observe,branch,loop,ret})
    return p
}

DIRECT_PARAMETER_INPUTS_HELPER :: "package main\nimport \"core:fmt\"\nobserve :: proc(sum,difference:int,label:string,gate:bool) { fmt.printf(\"input math: %d %d %s %t\\n\",sum,difference,label,gate) }\nprobe :: proc(label:string,seed:int) { fmt.printf(\"loop input: %s %d\\n\",label,seed) }\nmain :: proc() { a,b,label,gate:=integrate(10,3,\"demo\",true); fmt.printf(\"direct results: %d %d %s %t\\n\",a,b,label,gate); a,b,label,gate=integrate(10,3,\"other\",false); fmt.printf(\"direct results: %d %d %s %t\\n\",a,b,label,gate) }\n"

@test
direct_parameter_inputs_fan_out_into_math_calls_stores_returns_and_nested_scopes_compile_run :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=direct_parameter_inputs_project(t); g:=&p.graphs[0]; entry:=e.scope_by_id(g,g.root_scope).entry
    fanout:=make(map[e.Id]int,context.temp_allocator); defer delete(fanout)
    for link in g.links { if link.from_node==entry { socket:=e.socket_by_id(e.node_by_id(g,entry),link.from_socket,true); if socket!=nil && socket.kind==.Value { fanout[socket.id]+=1 } } }
    for parameter in g.params { testing.expectf(t,fanout[direct_parameter_input_socket(g,parameter.name)]>=2,"Input %s has direct value fan-out",parameter.name) }
    for node in g.nodes { if node.kind==.Read { testing.expect(t,node.name=="total","Only mutable local storage uses Read nodes in this authored fixture") } }
    root:=test_root(t,"direct-parameter-inputs"); files,diagnostics:=e.generate(&p,root); testing.expect(t,len(diagnostics)==0 && len(files)==1)
    if len(files)>0 { for expected in ([]string{"total: int = seed","observe((seed + offset), (seed - offset), label, gate)","if gate {","for index in int(0)..<offset","return total, seed, label, gate"}) { testing.expectf(t,strings.contains(files[0].content,expected),"Generated direct input expression %q",expected) } }
    store_test_run(t,&p,root,DIRECT_PARAMETER_INPUTS_HELPER,"input math: 13 7 demo true\nloop input: demo 10\nloop input: demo 10\nloop input: demo 10\ndirect results: 43 10 demo true\ninput math: 13 7 other false\nloop input: other 10\nloop input: other 10\nloop input: other 10\ndirect results: 37 10 other false")
}

@test
direct_parameter_inputs_save_reopen_and_signature_rename_keep_or_invalidate_visible_wires :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=direct_parameter_inputs_project(t); gid:=p.graphs[0].id; root:=test_root(t,"direct-parameter-persistence")
    testing.expect(t,e.save_project(root,&p)==""); reopened,error:=e.load_project(root); testing.expect(t,error==""); g:=e.graph_by_id(&reopened,gid)
    original_entry:=e.scope_by_id(g,g.root_scope).entry; original_seed_socket:=direct_parameter_input_socket(g,"seed")
    testing.expect(t,original_seed_socket!=0); for link,index in g.links { testing.expect(t,link.id==p.graphs[0].links[index].id && link.from_socket==p.graphs[0].links[index].from_socket && !link.broken,"Save/reopen retains direct input wire and socket identities") }
    store_test_run(t,&reopened,root,DIRECT_PARAMETER_INPUTS_HELPER,"direct results: 43 10 demo true")
    g.params[0].name="initial"; e.sync_signature(&reopened,gid)
    renamed_socket:=direct_parameter_input_socket(g,"initial"); testing.expect(t,renamed_socket!=0 && renamed_socket!=original_seed_socket)
    broken_count:=0; for link in g.links { if link.from_node==original_entry && link.from_socket==original_seed_socket { testing.expect(t,link.broken,"A removed signature socket leaves its existing wire visibly broken"); broken_count+=1 } }
    testing.expect(t,broken_count>=4); _,diagnostics:=e.generate(&reopened,root); testing.expect(t,len(diagnostics)>0,"A signature rename cannot silently regenerate old parameter wires")
    for &link in g.links { if link.from_node==original_entry && link.from_socket==original_seed_socket { link.from_socket=renamed_socket } }
    e.refresh_variable_links(g)
    files: [dynamic]e.Generated_File; files,diagnostics=e.generate(&reopened,root); testing.expect(t,len(diagnostics)==0 && len(files)==1)
    if len(files)>0 { testing.expect(t,strings.contains(files[0].content,"total: int = initial") && strings.contains(files[0].content,"return total, initial, label, gate"),"Reconnected direct wires emit the renamed parameter at every consumer") }
    store_test_run(t,&reopened,root,DIRECT_PARAMETER_INPUTS_HELPER,"direct results: 37 10 other false")
}

@test
direct_parameter_inputs_shadow_initializer_compiles_and_original_input_is_materialized_explicitly :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"shadow",".","main"); g:=e.graph_by_id(&p,gid)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="value",type_name="int"}); append(&g.results,e.Parameter{id=e.new_id(&p),name="original",type_name="int"},e.Parameter{id=e.new_id(&p),name="changed",type_name="int"}); e.sync_signature(&p,gid)
    entry:=e.scope_by_id(g,g.root_scope).entry; original:=store_test_named(&p,g,g.root_scope,.Variable,"original","int"); testing.expect(t,e.connect_value(&p,g,entry,0,original,0)=="")
    shadow:=store_test_named(&p,g,g.root_scope,.Variable,"value","int"); testing.expect(t,e.record_store_mode(&p,g,shadow,":=")==""); testing.expect(t,e.connect_value(&p,g,entry,0,shadow,0)=="")
    assignment:=store_test_named(&p,g,g.root_scope,.Assign,"value","int"); variable_test_default(t,g,assignment,"4")
    ret:=e.create_node(&p,g,.Return,g.root_scope,{}); testing.expect(t,e.connect_value(&p,g,original,0,ret,0)==""); testing.expect(t,e.connect_value(&p,g,shadow,0,ret,1)=="")
    store_test_chain(t,&p,g,[]e.Id{entry,original,shadow,assignment,ret})
    store_test_run(t,&p,test_root(t,"direct-parameter-shadow"),"package main\nimport \"core:fmt\"\nmain :: proc() { original,changed:=shadow(99); fmt.printf(\"shadow results: %d %d\\n\",original,changed) }\n","shadow results: 99 4")
    // A wire to Inputs retains the formal parameter's identity. Emitting the
    // shadowed name here would silently return 4 rather than the original 99.
    for i:=len(g.links)-1;i>=0;i-=1 { if g.links[i].to_node==ret && g.links[i].from_node==original { ordered_remove(&g.links,i) } }
    testing.expect(t,e.connect_value(&p,g,entry,0,ret,0)==""); _,diagnostics:=e.generate(&p,test_root(t,"direct-parameter-shadow-stale")); found:=false
    for diagnostic in diagnostics { if strings.contains(diagnostic.message,"Input parameter is shadowed") { found=true } }; testing.expect(t,found,"A direct Input wire after a local shadow cannot silently read different storage")
    for i:=len(g.links)-1;i>=0;i-=1 { if g.links[i].to_node==ret && g.links[i].from_node==entry { ordered_remove(&g.links,i) } }
    stale_read:=store_test_named(&p,g,g.root_scope,.Read,"value","int"); e.node_by_id(g,stale_read).callee_id=entry; testing.expect(t,e.connect_value(&p,g,stale_read,0,ret,0)==""); _,diagnostics=e.generate(&p,test_root(t,"direct-parameter-read-shadow-stale")); found=false
    for diagnostic in diagnostics { if strings.contains(diagnostic.message,"Parameter Read is shadowed") { found=true } }; testing.expect(t,found,"A saved Read explicitly bound to the parameter cannot silently switch to its local shadow")
}

@test
direct_parameter_inputs_reject_stale_names_types_and_nonroot_entry_values :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    for scenario in 0..<3 {
        p:=e.new_project(); gid:=e.create_graph(&p,"identity",".","main"); g:=e.graph_by_id(&p,gid); append(&g.params,e.Parameter{name="value",type_name="int"}); append(&g.results,e.Parameter{name="result",type_name="int"}); e.sync_signature(&p,gid)
        entry:=e.scope_by_id(g,g.root_scope).entry; ret:=e.create_node(&p,g,.Return,g.root_scope,{}); testing.expect(t,e.connect_value(&p,g,entry,0,ret,0)==""); testing.expect(t,e.connect_exec(&p,g,entry,ret)=="")
        switch scenario {
        case 0: e.node_by_id(g,entry).outputs[1].name="removed"
        case 1: g.params[0].type_name="i32"
        case 2:
            branch:=e.create_node(&p,g,.Branch,g.root_scope,{}); scope:=e.node_by_id(g,branch).body_scope; body_entry:=e.scope_by_id(g,scope).entry
            e.add_socket(&p,&e.node_by_id(g,body_entry).outputs,"value","int")
            report:=e.create_call(&p,g,scope,{},0,"report",[]e.Parameter{{name="value",type_name="int"}},nil)
            testing.expect(t,e.connect_value(&p,g,body_entry,0,report,0)==""); testing.expect(t,e.connect_exec(&p,g,body_entry,report)==""); variable_test_default(t,g,branch,"true")
            for &link in g.links { if link.from_node==entry && link.to_node==ret { link.to_node=branch; link.to_socket=e.node_by_id(g,branch).inputs[0].id } }; testing.expect(t,e.connect_exec(&p,g,branch,ret)=="")
        }
        _,diagnostics:=e.generate(&p,test_root(t,"direct-parameter-invalid")); testing.expectf(t,len(diagnostics)>0,"Scenario %d rejects a stale or invalid Inputs socket",scenario)
    }
}
