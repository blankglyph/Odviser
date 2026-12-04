package acceptance

import "base:runtime"
import "core:log"
import "core:testing"
import "core:os"
import "core:fmt"
import "core:strings"
import "core:time"
import "core:thread"
import "core:sync"
import "core:hash"
import "core:mem"
import e "../src/engine"

Temporary_Test_Project :: struct { t:^testing.T, path:string }
// Disposable projects are removed when the test passes and kept when it fails.
test_root :: proc(t:^testing.T,name:string) -> string {
    path:=e.temporary_project_path(name); _=os.make_directory_all(path)
    heap:=runtime.heap_allocator()
    project:=new(Temporary_Test_Project,heap)
    project^={t,strings.clone(path,heap)}
    // The runner reads its cleanup list after the test returns, so the list
    // cannot live in an arena the test destroys first.
    context.allocator=heap
    testing.cleanup(t,proc(data:rawptr) {
        project:=(^Temporary_Test_Project)(data)
        if testing.failed(project.t) { log.warnf("Kept the failed test's project: %s",project.path) }
        else {
            // The test's own allocators may already be released at this point.
            context=runtime.default_context()
            _=os.remove_all(project.path)
        }
        heap:=runtime.heap_allocator()
        delete(project.path,heap); free(project,heap)
    },project)
    return path
}
wait_job :: proc(t:^testing.T,j:^e.Job) {
    for _ in 0..<1000 { if e.job_done(j) { return }; time.sleep(10*time.Millisecond) }
    e.stop_job(j); testing.expect(t,false,"Background job timed out")
}
lit :: proc(p:^e.Project,g:^e.Graph,scope:e.Id,value:string,type_name:="i32") -> e.Id { id:=e.create_node(p,g,.Literal,scope,{0,0},type_name); e.node_by_id(g,id).value=value; return id }
complex_project :: proc() -> e.Project {
    p:=e.new_project(); calculate_id:=e.create_graph(&p,"calculate",".","main"); g:=e.graph_by_id(&p,calculate_id)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="seed",type_name="i32"}); append(&g.results,e.Parameter{id=e.new_id(&p),name="first",type_name="i32"},e.Parameter{id=e.new_id(&p),name="second",type_name="i32"}); e.sync_signature(&p,calculate_id)
    entry:=e.scope_by_id(g,g.root_scope).entry
    total:=e.create_node(&p,g,.Variable,g.root_scope,{0,0}); e.node_by_id(g,total).name="total"; _=e.connect_value(&p,g,entry,0,total,0)
    loop:=e.create_node(&p,g,.Range,g.root_scope,{0,0}); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"0"),0,loop,0); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"4"),0,loop,1)
    body:=e.node_by_id(g,loop).body_scope; add:=e.create_node(&p,g,.Add,body,{0,0}); read:=e.create_node(&p,g,.Read,body,{0,0}); e.node_by_id(g,read).name="total"
    _=e.connect_value(&p,g,read,0,add,0); _=e.connect_value(&p,g,loop,0,add,1)
    assignment:=e.create_node(&p,g,.Assign,body,{0,0}); e.node_by_id(g,assignment).name="total"; _=e.connect_value(&p,g,add,0,assignment,0); _=e.connect_exec(&p,g,e.scope_by_id(g,body).entry,assignment)
    condition:=e.create_node(&p,g,.Compare,g.root_scope,{0,0}); e.node_by_id(g,condition).operation=">"; read=e.create_node(&p,g,.Read,g.root_scope,{0,0}); e.node_by_id(g,read).name="total"
    _=e.connect_value(&p,g,read,0,condition,0); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"0"),0,condition,1)
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{0,0}); _=e.connect_value(&p,g,condition,0,branch,0)
    body=e.node_by_id(g,branch).body_scope; add=e.create_node(&p,g,.Add,body,{0,0}); _=e.connect_value(&p,g,read,0,add,0); _=e.connect_value(&p,g,lit(&p,g,body,"1"),0,add,1)
    assignment=e.create_node(&p,g,.Assign,body,{0,0}); e.node_by_id(g,assignment).name="total"; _=e.connect_value(&p,g,add,0,assignment,0); _=e.connect_exec(&p,g,e.scope_by_id(g,body).entry,assignment)
    other:=e.node_by_id(g,branch).else_scope; assignment=e.create_node(&p,g,.Assign,other,{0,0}); e.node_by_id(g,assignment).name="total"; _=e.connect_value(&p,g,lit(&p,g,other,"-1"),0,assignment,0); _=e.connect_exec(&p,g,e.scope_by_id(g,other).entry,assignment)
    while_cond:=e.create_node(&p,g,.Compare,g.root_scope,{0,0}); e.node_by_id(g,while_cond).operation="<"; _=e.connect_value(&p,g,read,0,while_cond,0); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"10"),0,while_cond,1)
    while_node:=e.create_node(&p,g,.While,g.root_scope,{0,0}); _=e.connect_value(&p,g,while_cond,0,while_node,0)
    body=e.node_by_id(g,while_node).body_scope; add=e.create_node(&p,g,.Add,body,{0,0}); _=e.connect_value(&p,g,read,0,add,0); _=e.connect_value(&p,g,lit(&p,g,body,"1"),0,add,1); assignment=e.create_node(&p,g,.Assign,body,{0,0}); e.node_by_id(g,assignment).name="total"; _=e.connect_value(&p,g,add,0,assignment,0); _=e.connect_exec(&p,g,e.scope_by_id(g,body).entry,assignment)
    multiply:=e.create_node(&p,g,.Multiply,g.root_scope,{0,0}); _=e.connect_value(&p,g,read,0,multiply,0); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"2"),0,multiply,1)
    ret:=e.create_node(&p,g,.Return,g.root_scope,{0,0}); _=e.connect_value(&p,g,read,0,ret,0); _=e.connect_value(&p,g,multiply,0,ret,1)
    _=e.connect_exec(&p,g,entry,total); _=e.connect_exec(&p,g,total,loop); _=e.connect_exec(&p,g,loop,branch); _=e.connect_exec(&p,g,branch,while_node); _=e.connect_exec(&p,g,while_node,ret)
    main_id:=e.create_graph(&p,"main",".","main"); g=e.graph_by_id(&p,main_id); target:=e.graph_by_id(&p,calculate_id)
    call:=e.create_call(&p,g,g.root_scope,{0,0},calculate_id,"calculate",target.params[:],target.results[:]); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"0"),0,call,0)
    params:=[2]e.Parameter{{name="a",type_name="i32"},{name="b",type_name="i32"}}; print:=e.create_call(&p,g,g.root_scope,{0,0},0,"print_pair",params[:],nil)
    _=e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,call); _=e.connect_exec(&p,g,call,print); _=e.connect_value(&p,g,call,0,print,0); _=e.connect_value(&p,g,call,1,print,1)
    return p
}
@test
demo_compile_and_run :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"demo"); p:=e.new_project(); testing.expect(t,e.create_demo_files(root,&p)=="")
    files,diagnostics:=e.generate(&p,root); testing.expect(t,len(diagnostics)==0); write_error:=e.write_generated(root,&p,files[:]); testing.expectf(t,write_error=="","%s (root=%s output=%s)",write_error,root,files[0].path)
    job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.contains(strings.to_string(job.output),"42"))
}
@test
control_flow_mutation_multiple_results :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"control-flow"); p:=complex_project()
    _=os.write_entire_file(e.join_path(root,"helpers.odin"),"package main\nimport \"core:fmt\"\nprint_pair :: proc(a,b:i32) { fmt.printf(\"%d %d\\n\",a,b) }\n")
    files,d:=e.generate(&p,root); for diagnostic in d { testing.expectf(t,false,"%s",diagnostic.message) }; testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.contains(strings.to_string(job.output),"10 20"))
}
@test
reject_types_cycles_and_scope_escapes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"test_proc",".","main"); g:=e.graph_by_id(&p,gid)
    a:=lit(&p,g,g.root_scope,"true","bool"); b:=e.create_node(&p,g,.Add,g.root_scope,{0,0}); testing.expect(t,e.connect_value(&p,g,a,0,b,0)!="")
    c:=e.create_node(&p,g,.Add,g.root_scope,{0,0}); testing.expect(t,e.connect_value(&p,g,b,0,c,0)==""); testing.expect(t,e.connect_value(&p,g,c,0,b,0)!="")
    branch:=e.create_node(&p,g,.Branch,g.root_scope,{0,0}); scope:=e.node_by_id(g,branch).body_scope; local:=lit(&p,g,scope,"5"); testing.expect(t,e.connect_value(&p,g,local,0,c,1)!="")
    node:=e.create_node(&p,g,.Assign,scope,{0,0}); testing.expect(t,e.connect_exec(&p,g,branch,node)!="")
}
@test
reject_call_result_before_execution :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"test_proc",".","main"); g:=e.graph_by_id(&p,gid); append(&g.results,e.Parameter{name="value",type_name="i32"}); e.sync_signature(&p,gid)
    results:=[1]e.Parameter{{name="value",type_name="i32"}}; call:=e.create_call(&p,g,g.root_scope,{0,0},0,"callee",nil,results[:]); ret:=e.create_node(&p,g,.Return,g.root_scope,{0,0}); _=e.connect_value(&p,g,call,0,ret,0); _=e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,ret)
    _,d:=e.generate(&p,"."); found:=false; for diagnostic in d { found=found || strings.contains(diagnostic.message,"before its execution") }; testing.expect(t,found)
}
@test
signature_updates_keep_and_break_links :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.demo_project(); target:=&p.graphs[0]; caller:=&p.graphs[1]; target_id:=target.id; prior:=len(caller.links); first:=target.params[0].name
    e.sync_signature(&p,target_id); testing.expect(t,len(caller.links)==prior); for l in caller.links { testing.expect(t,!l.broken) }
    target.params[0].name="renamed"; e.sync_signature(&p,target_id); broken:=false; for l in caller.links { broken=broken || l.broken }; testing.expect(t,broken); testing.expect(t,first=="x")
}
@test
persistence_history_annotations :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"storage"); p:=e.demo_project(); a:=e.annotation(&p,"demo::double_value"); a.notes="Useful helper"; a.tags="math favorite"; a.favorite=true
    history:e.History; e.checkpoint(&history,&p); original:=p.graphs[0].name; p.graphs[0].name="changed"; testing.expect(t,e.undo(&history,&p)); testing.expect(t,p.graphs[0].name==original); testing.expect(t,e.redo(&history,&p)); testing.expect(t,p.graphs[0].name=="changed")
    testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err==""); testing.expect(t,loaded.annotations[0].notes=="Useful helper"); testing.expect(t,loaded.graphs[1].links[0].from_socket==p.graphs[1].links[0].from_socket)
}
@test
generation_determinism_and_conflicts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"conflict"); p:=e.demo_project(); files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); second,_:=e.generate(&p,root); testing.expect(t,files[0].content==second[0].content); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    text:=e.cat(files[0].content,"\n// handwritten modification\n"); _=os.write_entire_file(files[0].path,text); testing.expect(t,e.write_generated(root,&p,files[:])!=""); data,_:=os.read_entire_file(files[0].path,context.allocator); testing.expect(t,string(data)==text)
}
@test
compiler_diagnostics_select_the_call :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"diagnostic"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); id:=e.create_call(&p,g,g.root_scope,{0,0},0,"missing_procedure",nil,nil); _=e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,id)
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])==""); job:=e.start_job(.Check,root,p.config,files[0].mappings[:]); defer e.destroy_job(job); wait_job(t,job)
    testing.expect(t,job.exit_code!=0); found:=false; for diagnostic in job.diagnostics { found=found || diagnostic.graph==gid && diagnostic.node==id }; testing.expect(t,found)
}
@test
stop_running_executable :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"stop"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); loop:=e.create_node(&p,g,.While,g.root_scope,{0,0}); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"true","bool"),0,loop,0); _=e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,loop)
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])==""); job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job)
    running:=false
    for _ in 0..<500 { sync.mutex_lock(&job.mutex); running=strings.contains(strings.to_string(job.output),"--- Running ---"); sync.mutex_unlock(&job.mutex); if running || e.job_done(job) { break }; time.sleep(10*time.Millisecond) }
    testing.expect(t,running); e.stop_job(job); wait_job(t,job); testing.expect(t,job.exit_code!=0)
}
@test
catalog_source_preservation_and_relationships :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/explore"); source:=e.join_path(root,"main.odin"); before,_:=os.read_entire_file(source,context.allocator); config:=e.Config{target="windows_amd64"}; c:=e.build_catalog(root,&config); after,_:=os.read_entire_file(source,context.allocator); testing.expect(t,hash.fnv64a(before)==hash.fnv64a(after))
    proc_found,type_found,overload_found,generic_found,call_found,indirect_found,inactive_found:=false,false,false,false,false,false,false
    for &entry in c.entries { if entry.name=="calculate" { proc_found=true; projection:=e.body_projection(&entry); testing.expect(t,projection.read_only); has_defer:=false; for n in projection.nodes { has_defer=has_defer || n.kind==.Defer && n.body_scope!=0 }; testing.expect(t,has_defer) }; if entry.name=="Vector" { type_found=true }; if entry.kind==.Overload { overload_found=true }; if entry.name=="identity" { generic_found=!entry.callable }; if entry.name=="linux_only" { inactive_found=!entry.active } }
    for relation in c.relations { if relation.label=="math.double" { call_found=!relation.unresolved }; if relation.label=="callback" { indirect_found=relation.unresolved } }
    testing.expect(t,proc_found && type_found && overload_found && generic_found && call_found && indirect_found && inactive_found)
}

dataflow_fixture_catalog :: proc() -> e.Catalog {
    config:=e.Config{target="windows_amd64"}
    return e.build_catalog(e.absolute_path("tests/fixtures/dataflow"),&config)
}
dataflow_fixture_entry :: proc(c:^e.Catalog,name:string) -> ^e.Catalog_Entry {
    for &entry in c.entries { if entry.name==name && entry.kind==.Procedure { return &entry } }; return nil
}
dataflow_node :: proc(g:^e.Graph,kind:e.Node_Kind,name:string,scope:e.Id=0) -> ^e.Node {
    for &node in g.nodes { if node.kind==kind && node.name==name && (scope==0 || node.scope==scope) { return &node } }; return nil
}
dataflow_value_socket :: proc(node:^e.Node,output:bool,type_name:string,name:="") -> ^e.Socket {
    if node==nil { return nil }
    if output { for &socket in node.outputs { if socket.kind==.Value && socket.type_name==type_name && (name=="" || socket.name==name) { return &socket } } }
    else { for &socket in node.inputs { if socket.kind==.Value && socket.type_name==type_name && (name=="" || socket.name==name) { return &socket } } }
    return nil
}
dataflow_link :: proc(g:^e.Graph,from:e.Id,out:^e.Socket,to:e.Id,input:^e.Socket) -> bool {
    if out==nil || input==nil { return false }
    for link in g.links { if !link.broken && link.from_node==from && link.from_socket==out.id && link.to_node==to && link.to_socket==input.id { return true } }; return false
}

@test
source_body_has_typed_call_arguments_results_and_variable_storage :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"main"); testing.expect(t,entry!=nil,"Fixture main is indexed"); if entry==nil { return }
    g:=e.body_projection(entry,&c); testing.expect(t,g.read_only)
    call:=dataflow_node(&g,.Call,"first_nonempty_path"); stored:=dataflow_node(&g,.Variable,"selected_path",g.root_scope)
    testing.expect(t,call!=nil && stored!=nil,"Procedure calls and variable storage have separate nodes"); if call==nil || stored==nil { return }
    target:=dataflow_fixture_entry(&c,"first_nonempty_path"); testing.expect(t,target!=nil); if target!=nil { testing.expect(t,call.callee==target.key,"Call links to the resolved procedure declaration") }
    paths:=dataflow_value_socket(call,false,"[]string","paths"); result:=dataflow_value_socket(call,true,"string")
    initial:=dataflow_value_socket(stored,false,"string","initial"); variable_value:=dataflow_value_socket(stored,true,"string","value")
    testing.expect(t,paths!=nil && result!=nil,"Call has a paths: []string input and a string result output")
    testing.expect(t,initial!=nil && variable_value!=nil && stored.type_name=="string","Stored variable keeps its string type on both value sockets")
    testing.expect(t,dataflow_link(&g,call.id,result,stored.id,initial),"Procedure result flows into the variable initializer")
    array:^e.Node
    for &node in g.nodes { if node.kind==.Construct && node.type_name=="[]string" { array=&node; break } }
    testing.expect(t,array!=nil,"Slice literal has a value-producing construction node"); if array==nil { return }
    testing.expect(t,dataflow_link(&g,array.id,dataflow_value_socket(array,true,"[]string"),call.id,paths),"Slice value is the procedure argument")
    normalized:=dataflow_node(&g,.Call,"paths.normalize"); testing.expect(t,normalized!=nil,"Nested argument calls stay visible"); if normalized==nil { return }
    normalize_entry:=dataflow_fixture_entry(&c,"normalize"); testing.expect(t,normalize_entry!=nil); if normalize_entry!=nil { testing.expect(t,normalized.callee==normalize_entry.key,"Imported nested call resolves to its declaration") }
    testing.expect(t,dataflow_link(&g,normalized.id,dataflow_value_socket(normalized,true,"string"),array.id,dataflow_value_socket(array,false,"string","[0]")),"Nested call result flows into the first slice element")
    original_links:=len(g.links); p:=e.new_project()
    testing.expect(t,e.connect_value(&p,&g,call.id,0,stored.id,0)!="" && len(g.links)==original_links,"Source projections reject editing")
}

@test
source_body_variable_reads_preserve_binding_and_shadowing :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"main"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&c)
    outer:=dataflow_node(&g,.Variable,"selected_path",g.root_scope); inner:^e.Node
    for &node in g.nodes { if node.kind==.Variable && node.name=="selected_path" && node.scope!=g.root_scope { inner=&node; break } }
    testing.expect(t,outer!=nil && inner!=nil,"Shadowed declarations are represented in their own scopes"); if outer==nil || inner==nil { return }
    testing.expect(t,outer.id!=inner.id && e.within_scope(&g,inner.scope,outer.scope))
    action:=dataflow_node(&g,.Defer,"Defer",g.root_scope)
    testing.expect(t,action!=nil); if action==nil { return }
    outer_reads,inner_reads,deferred_reads:=0,0,0
    for &node in g.nodes {
        if node.kind!=.Read || node.name!="selected_path" { continue }
        value:=dataflow_value_socket(&node,true,"string","value"); testing.expect(t,value!=nil,"Every reuse exposes a typed string output")
        if node.callee_id==outer.id {
            if node.scope==action.body_scope { deferred_reads+=1 }
            else { outer_reads+=1; testing.expect(t,node.scope==g.root_scope,"Reads after the nested scope refer to the outer variable") }
        }
        else if node.callee_id==inner.id { inner_reads+=1; testing.expect(t,node.scope==inner.scope,"Shadowed reads stay with the inner declaration") }
        else { testing.expect(t,false,"Variable read must identify its declaration") }
        connected:=false
        for link in g.links { if !link.broken && link.from_node==node.id { consumer:=e.node_by_id(&g,link.to_node); if consumer!=nil && consumer.kind==.Call { connected=true } } }
        testing.expect(t,connected,"A variable reuse supplies a downstream call argument")
    }
    testing.expect(t,outer_reads==4 && inner_reads==1 && deferred_reads==1,"Immediate and deferred reads resolve to the correct declaration after shadowing")
}

@test
source_body_parameters_returns_and_multiple_results_are_typed :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"pass_through"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&c)
    root_entry:=e.node_by_id(&g,e.scope_by_id(&g,g.root_scope).entry); read:=dataflow_node(&g,.Read,"value"); ret:^e.Node
    for &node in g.nodes { if node.kind==.Return { ret=&node; break } }
    testing.expect(t,dataflow_value_socket(root_entry,true,"string","value")!=nil,"Procedure entry exposes the typed parameter")
    testing.expect(t,read==nil && ret!=nil,"A nearby parameter use connects directly from Inputs"); if ret!=nil {
        testing.expect(t,dataflow_link(&g,root_entry.id,dataflow_value_socket(root_entry,true,"string","value"),ret.id,dataflow_value_socket(ret,false,"string")),"Typed Inputs value flows directly into the nearby string return")
    }
    entry=dataflow_fixture_entry(&c,"main"); testing.expect(t,entry!=nil); if entry==nil { return }; g=e.body_projection(entry,&c)
    call:=dataflow_node(&g,.Call,"resolve"); resolved:=dataflow_node(&g,.Variable,"resolved"); found:=dataflow_node(&g,.Variable,"found")
    testing.expect(t,call!=nil && resolved!=nil && found!=nil,"Each returned value has separate variable storage"); if call==nil || resolved==nil || found==nil { return }
    testing.expect(t,dataflow_link(&g,call.id,dataflow_value_socket(call,true,"string","resolved"),resolved.id,dataflow_value_socket(resolved,false,"string","initial")),"First named result initializes the string variable")
    testing.expect(t,dataflow_link(&g,call.id,dataflow_value_socket(call,true,"bool","found"),found.id,dataflow_value_socket(found,false,"bool","initial")),"Second named result initializes the bool variable")
}

@test
source_body_unpacks_multiple_call_results_into_argument_inputs :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"main"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&c)
    consumer:=dataflow_node(&g,.Call,"consume_pair"); testing.expect(t,consumer!=nil,"Tuple-consuming call is projected"); if consumer==nil { return }
    value:=dataflow_value_socket(consumer,false,"string","value"); found:=dataflow_value_socket(consumer,false,"bool","found")
    testing.expect(t,value!=nil && found!=nil,"Consumer keeps both distinct typed parameter inputs"); if value==nil || found==nil { return }
    value_link,found_link:=e.incoming(&g,consumer.id,value.id),e.incoming(&g,consumer.id,found.id)
    testing.expect(t,value_link!=nil && found_link!=nil,"All results of a nested call supply positional arguments"); if value_link==nil || found_link==nil { return }
    testing.expect(t,value_link.from_node==found_link.from_node,"Both arguments come from the same nested procedure call")
    producer:=e.node_by_id(&g,value_link.from_node); testing.expect(t,producer!=nil && producer.kind==.Call && producer.name=="resolve"); if producer==nil { return }
    resolved_output:=dataflow_value_socket(producer,true,"string","resolved"); found_output:=dataflow_value_socket(producer,true,"bool","found")
    testing.expect(t,resolved_output!=nil && found_output!=nil,"Nested procedure has both typed result sockets"); if resolved_output==nil || found_output==nil { return }
    testing.expect(t,resolved_output.id!=found_output.id && value_link.from_socket==resolved_output.id && found_link.from_socket==found_output.id,"Result order maps the string and bool outputs to the correct separate inputs")
}

@test
source_body_distinguishes_string_index_iteration_and_map_range_types :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"type_edges"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&c)
    indexed:=dataflow_node(&g,.Field,"Index"); stored:=dataflow_node(&g,.Variable,"byte_value")
    testing.expect(t,indexed!=nil && stored!=nil,"String indexing and its stored result are projected"); if indexed==nil || stored==nil { return }
    testing.expect(t,dataflow_value_socket(indexed,false,"string","collection")!=nil,"Index expression reads the string collection")
    testing.expect(t,dataflow_link(&g,indexed.id,dataflow_value_socket(indexed,true,"u8","value"),stored.id,dataflow_value_socket(stored,false,"u8","initial")),"String indexing produces a byte rather than a rune")
    testing.expect(t,stored.type_name=="u8" && dataflow_value_socket(stored,true,"u8","value")!=nil,"Indexed byte storage preserves u8")
    string_range,map_range:^e.Node
    for &node in g.nodes { if node.kind==.Range {
        if dataflow_value_socket(&node,false,"string","iterable")!=nil { string_range=&node }
        if dataflow_value_socket(&node,false,"map[string]bool","iterable")!=nil { map_range=&node }
    } }
    testing.expect(t,string_range!=nil && map_range!=nil,"String and map iteration have separate typed range nodes"); if string_range==nil || map_range==nil { return }
    testing.expect(t,dataflow_value_socket(string_range,true,"rune","character")!=nil && dataflow_value_socket(string_range,true,"int","offset")!=nil,"String iteration exposes a rune and its int byte offset")
    testing.expect(t,dataflow_value_socket(map_range,true,"string","key")!=nil && dataflow_value_socket(map_range,true,"bool","item")!=nil,"Map iteration exposes key and value types rather than an array index")
    character:=dataflow_node(&g,.Read,"character",string_range.body_scope); offset:=dataflow_node(&g,.Read,"offset",string_range.body_scope)
    key:=dataflow_node(&g,.Read,"key",map_range.body_scope); item:=dataflow_node(&g,.Read,"item",map_range.body_scope)
    testing.expect(t,character!=nil && character.callee_id==string_range.id && dataflow_value_socket(character,true,"rune","value")!=nil,"String loop variable reuse preserves its rune binding")
    testing.expect(t,offset!=nil && offset.callee_id==string_range.id && dataflow_value_socket(offset,true,"int","value")!=nil,"String offset reuse preserves its int binding")
    testing.expect(t,key!=nil && key.callee_id==map_range.id && dataflow_value_socket(key,true,"string","value")!=nil,"Map key reuse preserves its key binding")
    testing.expect(t,item!=nil && item.callee_id==map_range.id && dataflow_value_socket(item,true,"bool","value")!=nil,"Map value reuse preserves its bool binding")
}

@test
catalog_unique_active_entry_is_order_independent_and_rejects_ambiguity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    key:="sample::resolve"
    candidates:=[3]e.Catalog_Entry{
        {key=key,name="inactive",kind=.Procedure,active=false},
        {key=key,name="conditional",kind=.Procedure,active=true,conditional=true},
        {key=key,name="chosen",kind=.Procedure,active=true},
    }
    orders:=[][3]int{{0,1,2},{0,2,1},{1,0,2},{1,2,0},{2,0,1},{2,1,0}}
    for order in orders {
        c:e.Catalog
        for index in order { append(&c.entries,candidates[index]) }
        append(&c.entries,e.Catalog_Entry{key="sample::other",name="unrelated",kind=.Procedure,active=true})
        chosen:=e.unique_active_catalog_entry(&c,key)
        testing.expect(t,chosen!=nil && chosen.name=="chosen","Only the unconditional active declaration resolves, independent of catalog order")
        testing.expect(t,e.unique_active_catalog_entry(&c,"sample::missing")==nil,"An absent declaration stays unresolved")
        append(&c.entries,e.Catalog_Entry{key=key,name="duplicate",kind=.Procedure,active=true})
        testing.expect(t,e.unique_active_catalog_entry(&c,key)==nil,"Multiple unconditional active declarations remain ambiguous")
    }
    unavailable:e.Catalog; append(&unavailable.entries,candidates[0],candidates[1])
    testing.expect(t,e.unique_active_catalog_entry(&unavailable,key)==nil,"Inactive and conditional declarations alone cannot resolve a call")
    ambiguous:=[3]e.Catalog_Entry{candidates[2],{key=key,name="duplicate",kind=.Procedure,active=true},candidates[1]}
    for order in orders {
        c:e.Catalog; for index in order { append(&c.entries,ambiguous[index]) }
        testing.expect(t,e.unique_active_catalog_entry(&c,key)==nil,"Ambiguous active definitions never resolve by taking the first catalog entry")
    }
}

@test
source_body_projection_preserves_files_and_defer_location :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/dataflow"); filenames:=[]string{"main.odin","lib/paths.odin"}; before:[dynamic]u64
    for filename in filenames { source,err:=os.read_entire_file(e.join_path(root,filename),context.allocator); testing.expect(t,err==nil); append(&before,hash.fnv64a(source)) }
    c:=dataflow_fixture_catalog(); entry:=dataflow_fixture_entry(&c,"main"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&c)
    preserved:=false
    for node in g.nodes { if node.kind==.Defer && node.body_scope!=0 && strings.contains(node.value,"defer consume(selected_path)") { preserved=node.source.file!="" && node.source.line>0 } }
    testing.expect(t,preserved,"Defer keeps its source text and location")
    for filename,i in filenames { source,err:=os.read_entire_file(e.join_path(root,filename),context.allocator); testing.expect(t,err==nil && hash.fnv64a(source)==before[i],"Source indexing and projection preserve the input files") }
}

@test
structured_duplication_and_saved_explorer_layout :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=complex_project(); g:=&p.graphs[0]; loop:e.Id
    for n in g.nodes { if n.kind==.Range { loop=n.id; break } }; original:=e.node_by_id(g,loop)^; count:=len(g.nodes)
    copied:=e.duplicate_nodes(&p,g,([]e.Id{loop})[:]); testing.expect(t,len(copied)==1); duplicate:=e.node_by_id(g,copied[0])
    testing.expect(t,duplicate.body_scope!=original.body_scope); testing.expect(t,len(g.nodes)>count+1); testing.expect(t,len(e.validate_graph(g))==0)
    child_start:=e.scope_exec_start(g,duplicate.body_scope); testing.expect(t,child_start!=0,"The duplicated body starts at its ordered Store")
    anchored:=false; for node in g.nodes { if node.scope==duplicate.body_scope && node.kind==.Assign { anchored=node.id==child_start && node.id!=e.scope_exec_start(g,original.body_scope) } }
    testing.expect(t,anchored,"Duplicating a body preserves its Store execution route with the remapped identity")
    e.delete_node(g,duplicate.id); testing.expect(t,len(g.nodes)==count)
    view:=g^; view.pan={17,25}; view.zoom=0.75; view.nodes[0].position={12,44}; view.nodes[0].collapsed=true; e.store_layout(&p,"fixture-body",&view)
    root:=test_root(t,"layout"); testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err=="")
    view.pan={0,0}; view.zoom=1; view.nodes[0].position={0,0}; view.nodes[0].collapsed=false; testing.expect(t,e.apply_layout(&loaded,"fixture-body",&view)); testing.expect(t,view.pan==e.Vec2{17,25} && view.zoom==0.75 && view.nodes[0].collapsed)
}

@test
struct_enum_cast_and_ordered_side_effects :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); append(&p.types,e.Type_Declaration{id=e.new_id(&p),name="Pair",package_dir=".",package_name="main",fields=make([dynamic]e.Parameter)},e.Type_Declaration{id=e.new_id(&p),name="Mode",kind=.Enum,package_dir=".",package_name="main",values=make([dynamic]string)})
    append(&p.types[0].fields,e.Parameter{name="x",type_name="i32"}); append(&p.types[1].values,"Active","Idle")
    gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    construct:=e.create_node(&p,g,.Construct,g.root_scope,{0,0},"Pair"); params:=[1]e.Parameter{{name="x",type_name="i32"}}; e.sync_sockets(&p,&e.node_by_id(g,construct).inputs,params[:]); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"7"),0,construct,0)
    field:=e.create_node(&p,g,.Field,g.root_scope,{0,0}); e.node_by_id(g,field).value="x"; _=e.connect_value(&p,g,construct,0,field,0)
    cast_node:=e.create_node(&p,g,.Cast,g.root_scope,{0,0},"i64"); _=e.connect_value(&p,g,field,0,cast_node,0)
    args:=[2]e.Parameter{{name="x",type_name="i64"},{name="mode",type_name="Mode"}}
    first:=e.create_call(&p,g,g.root_scope,{0,0},0,"record",args[:],nil); second:=e.create_call(&p,g,g.root_scope,{0,0},0,"record",args[:],nil)
    _=e.connect_value(&p,g,cast_node,0,first,0); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"Mode.Active","Mode"),0,first,1)
    _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"8","i64"),0,second,0); _=e.connect_value(&p,g,lit(&p,g,g.root_scope,"Mode.Idle","Mode"),0,second,1)
    _=e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,first); _=e.connect_exec(&p,g,first,second)
    root:=test_root(t,"types"); _=os.write_entire_file(e.join_path(root,"helpers.odin"),"package main\nimport \"core:fmt\"\nrecord :: proc(x:i64, mode:Mode) { fmt.printf(\"%d %v\\n\",x,mode) }\n")
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    j:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(j); wait_job(t,j); testing.expectf(t,j.exit_code==0,"%s",strings.to_string(j.output)); testing.expect(t,strings.contains(strings.to_string(j.output),"7 Active\n8 Idle"))
}

@test
scope_cycles_and_signature_diagnostics :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    g.scopes[0].parent=g.root_scope; testing.expect(t,len(e.validate_graph(g))>0); g.scopes[0].parent=0
    append(&g.params,e.Parameter{name="value",type_name="UnknownType"}); e.sync_signature(&p,gid)
    root:=test_root(t,"signature"); files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    j:=e.start_job(.Check,root,p.config,files[0].mappings[:]); defer e.destroy_job(j); wait_job(t,j); found:=false
    for diagnostic in j.diagnostics { if diagnostic.graph==gid && diagnostic.node==0 { found=true } }; testing.expect(t,found)
}

@test
portable_paths_collections_and_build_tags :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"collections"); lib:=e.join_path(root,"library"); _=os.make_directory_all(lib)
    _=os.write_entire_file(e.join_path(root,"main.odin"),"package main\nimport util \"tools:library\"\nConsumer :: struct { value:util.Value }\nmain :: proc() { _ = util.make_value() }\n")
    _=os.write_entire_file(e.join_path(lib,"types.odin"),"package util\nValue :: struct { x:i32 }\nmake_value :: proc() -> Value { return Value{} }\nforeign system { external_proc :: proc(x:i32) -> i32 --- }\n")
    _=os.write_entire_file(e.join_path(root,"restricted.odin"),"#+build linux\npackage main\nlinux_tagged :: 42\n")
    config:=e.Config{target="windows_amd64"}; append(&config.collections,e.Collection{"tools",root}); c:=e.build_catalog(root,&config)
    call_found,tag_found,foreign_found,type_relation:=false,false,false,false
    for relation in c.relations { if relation.label=="util.make_value" { call_found=!relation.unresolved }; if relation.kind==.Type && relation.label=="util.Value" { type_relation=!relation.unresolved } }
    for &entry in c.entries { if entry.name=="linux_tagged" { tag_found=!entry.active }; if entry.name=="external_proc" { foreign_found=entry.kind==.Foreign }; if entry.name=="make_value" { params:=e.qualified_parameters(&c,&entry,"util",entry.results[:]); testing.expect(t,params[0].type_name=="util.Value") } }
    testing.expect(t,call_found && tag_found && foreign_found && type_relation)
    missing:=e.absolute_path(e.join_path(root,"not-created","generated.odin")); testing.expect(t,missing!="" && os.is_absolute_path(missing)); relative,ok:=e.relative_path(root,missing); testing.expect(t,ok && relative=="not-created/generated.odin")
}
