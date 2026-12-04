package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
variable_declaration_demo_compiles_runs_and_survives_save_reopen :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"variable-declarations-demo"); p:=e.new_project()
    creation_error:=e.create_variable_declaration_demo_files(root,&p)
    testing.expectf(t,creation_error=="","%s",creation_error); if creation_error!="" { return }
    files,diagnostics:=e.generate(&p,root)
    for diagnostic in diagnostics { testing.expectf(t,diagnostic.warning,"%s",diagnostic.message) }
    testing.expect(t,len(files)==1,"All generated procedures share one Odin package")
    if len(files)!=1 || len(diagnostics)!=0 { return }
    file:=files[0]
    loaded,load_error:=e.load_project(root); testing.expectf(t,load_error=="","%s",load_error)
    if load_error!="" { return }
    regenerated,reopened_diagnostics:=e.generate(&loaded,root)
    testing.expect(t,len(reopened_diagnostics)==0 && len(regenerated)==1)
    if len(regenerated)!=1 { return }
    testing.expect(t,file.content==regenerated[0].content,"Save/reopen generates identical declarations, assignments, and execution order")
    testing.expect(t,len(file.mappings)==len(regenerated[0].mappings),"Save/reopen preserves generated node attribution")
    for mapping,i in file.mappings {
        if i<len(regenerated[0].mappings) { testing.expect(t,mapping==regenerated[0].mappings[i],"The same generated line maps to the same authored node") }
    }
    for &g in loaded.graphs { for &node in g.nodes {
        if !e.is_variable_node(&node) || node.kind==.Read { continue }
        found:=false; for mapping in file.mappings { if mapping.graph==g.id && mapping.node==node.id { found=true; break } }
        testing.expectf(t,found,"The generated declaration/assignment for %s (node %d) has source attribution",node.name,node.id)
    } }
    job:=e.start_job(.Build,root,loaded.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    output:=strings.to_string(job.output)
    testing.expectf(t,job.exit_code==0,"Generated Odin must compile and run: %s",output)
    expected:="zero initialization: a=0 b=0\nvariables: a=9 b=6 count=18 doubled=36 remainder=14 sum=50 difference=22 label=variable demo code=9\nall variable declaration and assignment checks passed"
    testing.expectf(t,strings.contains(output,expected),"Expected all runtime checks and values in %s",output)
    // Creation refuses existing artifacts without touching them. This matters
    // because the public CLI is also used for the editable, local demo.
    project_before,_:=os.read_entire_file(e.project_path(root),context.allocator)
    source_before,_:=os.read_entire_file(file.path,context.allocator)
    testing.expect(t,e.create_variable_declaration_demo_files(root,&p)!="")
    project_after,_:=os.read_entire_file(e.project_path(root),context.allocator)
    source_after,_:=os.read_entire_file(file.path,context.allocator)
    testing.expect(t,string(project_before)==string(project_after) && string(source_before)==string(source_after),"An existing demo remains intact")
}

@test
variable_declaration_demo_source_projects_types_and_simultaneous_groups :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"variable-declarations-projection"); p:=e.new_project()
    creation_error:=e.create_variable_declaration_demo_files(root,&p)
    testing.expectf(t,creation_error=="","%s",creation_error); if creation_error!="" { return }
    catalog:=e.build_catalog(root,&p.config)
    main:=dataflow_fixture_entry(&catalog,"main"); testing.expect(t,main!=nil)
    if main==nil { return }
    g:=e.body_projection(main,&catalog)
    testing.expect(t,g.read_only,"Generated Odin can be inspected as a source graph")
    zero_a:=dataflow_node(&g,.Declare,"a",g.root_scope); zero_b:=dataflow_node(&g,.Declare,"b",g.root_scope)
    count:=dataflow_node(&g,.Variable,"count",g.root_scope)
    label:=dataflow_node(&g,.Variable,"label",g.root_scope); code:=dataflow_node(&g,.Variable,"code",g.root_scope)
    testing.expect(t,zero_a!=nil && zero_b!=nil && count!=nil && label!=nil && code!=nil)
    if zero_a==nil || zero_b==nil || count==nil || label==nil || code==nil { return }
    testing.expect(t,zero_a.type_name=="int" && zero_b.type_name=="int" && zero_a.assignment_group!=0 && zero_a.assignment_group==zero_b.assignment_group,"Explicit zero declarations preserve their shared statement and type")
    testing.expect(t,e.store_statement_mode(count)==":" && count.type_name=="int","Typed initialized declaration retains its explicit type")
    testing.expect(t,e.store_statement_mode(label)==":=" && e.store_statement_mode(code)==":=" && label.assignment_group!=0 && label.assignment_group==code.assignment_group,"Mixed inferred declarations retain one simultaneous statement")
    testing.expectf(t,label.type_name=="string" && code.type_name=="int","Mixed inferred declaration has string/int sockets, got %s/%s",label.type_name,code.type_name)
    swapped,mixed_assignment:=false,false
    for &node in g.nodes {
        if node.kind!=.Assign || node.assignment_group==0 { continue }
        members:=e.store_statement_members(&g,node.id); defer delete(members)
        if len(members)!=2 { continue }
        a,b:=e.node_by_id(&g,members[0]),e.node_by_id(&g,members[1])
        if a==nil || b==nil { continue }
        if a.name=="a" && b.name=="b" {
            left,right:=store_test_input(&g,a.id),store_test_input(&g,b.id)
            if left!=nil && right!=nil {
                left_link,right_link:=e.incoming(&g,a.id,left.id),e.incoming(&g,b.id,right.id)
                if left_link!=nil && right_link!=nil {
                    old_b,old_a:=e.node_by_id(&g,left_link.from_node),e.node_by_id(&g,right_link.from_node)
                    swapped=swapped || old_b!=nil && old_a!=nil && old_b.name=="b" && old_a.name=="a"
                }
            }
        }
        if a.name=="label" && b.name=="code" { mixed_assignment=e.store_statement_mode(a)=="=" && a.type_name=="string" && b.type_name=="int" }
    }
    testing.expect(t,swapped,"Projected swap preserves both pre-assignment values")
    testing.expect(t,mixed_assignment,"Heterogeneous assignment retains both target types")
    for name in ([]string{"derive_pair","blend_pair"}) {
        entry:=dataflow_fixture_entry(&catalog,name)
        testing.expectf(t,entry!=nil && len(entry.results)==2,"Generated procedure %s preserves both results",name)
    }
}
