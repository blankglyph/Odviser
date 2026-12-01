package engine

import "core:fmt"
import "core:os"
import "core:strings"

// This fixture is authored from nodes, rather than projected from handwritten
// Odin. Its helpers make declaration and assignment mistakes observable.
Declaration_Demo_Stores :: struct {
    first, last: Id,
    rows: [dynamic]Id,
}

declaration_demo_stores :: proc(p:^Project,g:^Graph,names,types,defaults:[]string,mode:string,pos:Vec2) -> Declaration_Demo_Stores {
    result:Declaration_Demo_Stores
    group:Id; if len(names)>1 { group=new_id(p) }
    for name,i in names {
        kind:=Node_Kind.Variable
        if mode=="=" { kind=.Assign } else if mode=="zero" { kind=.Declare }
        id:=create_node(p,g,kind,g.root_scope,{pos.x+f32(i)*300,pos.y},types[i])
        n:=node_by_id(g,id); n.name=strings.clone(name); n.operation=mode; n.assignment_group=group
        if len(defaults)>i && defaults[i]!="" {
            for &input in n.inputs { if input.kind==.Value { input.has_default=true; input.default_value=strings.clone(defaults[i]); break } }
        }
        if result.first==0 { result.first=id }
        if result.last!=0 { _=connect_exec(p,g,result.last,id) }
        result.last=id; append(&result.rows,id)
    }
    return result
}

declaration_demo_read :: proc(p:^Project,g:^Graph,name,type_name:string,binding:Id,pos:Vec2) -> Id {
    id:=create_node(p,g,.Read,g.root_scope,pos,type_name)
    n:=node_by_id(g,id); n.name=strings.clone(name); n.callee_id=binding
    return id
}

declaration_demo_pair_proc :: proc(p:^Project,name:string,blend:bool) -> Id {
    id:=create_graph(p,name,".","main"); g:=graph_by_id(p,id)
    if blend {
        append(&g.params,Parameter{id=new_id(p),name="first",type_name="int"},Parameter{id=new_id(p),name="second",type_name="int"})
        append(&g.results,Parameter{id=new_id(p),name="sum",type_name="int"},Parameter{id=new_id(p),name="difference",type_name="int"})
    } else {
        append(&g.params,Parameter{id=new_id(p),name="base",type_name="int"})
        append(&g.results,Parameter{id=new_id(p),name="doubled",type_name="int"},Parameter{id=new_id(p),name="remainder",type_name="int"})
    }
    sync_signature(p,id)
    first_kind:=Node_Kind.Multiply; if blend { first_kind=.Add }
    first:=create_node(p,g,first_kind,g.root_scope,{0,-140},"int")
    second:=create_node(p,g,.Subtract,g.root_scope,{0,160},"int")
    ret:=create_node(p,g,.Return,g.root_scope,{360,0})
    entry:=scope_by_id(g,g.root_scope).entry
    _=connect_value(p,g,entry,0,first,0); _=connect_value(p,g,entry,0,second,0)
    if blend {
        _=connect_value(p,g,entry,1,first,1); _=connect_value(p,g,entry,1,second,1)
    } else {
        for &input in node_by_id(g,first).inputs { if input.name=="b" { input.has_default=true; input.default_value="2" } }
        for &input in node_by_id(g,second).inputs { if input.name=="b" { input.has_default=true; input.default_value="4" } }
    }
    _=connect_value(p,g,first,0,ret,0); _=connect_value(p,g,second,0,ret,1); _=connect_exec(p,g,entry,ret)
    return id
}

variable_declaration_demo_project :: proc() -> Project {
    p:=new_project()
    derive_id:=declaration_demo_pair_proc(&p,"derive_pair",false)
    blend_id:=declaration_demo_pair_proc(&p,"blend_pair",true)
    main_id:=create_graph(&p,"main",".","main"); g:=graph_by_id(&p,main_id)
    zero:=declaration_demo_stores(&p,g,[]string{"a","b"},[]string{"int","int"},nil,"zero",{0,0})
    _=connect_exec(&p,g,scope_by_id(g,g.root_scope).entry,zero.first)
    zero_params:=[2]Parameter{{name="a",type_name="int"},{name="b",type_name="int"}}
    zero_check:=create_call(&p,g,g.root_scope,{660,0},0,"verify_zero",zero_params[:],nil)
    _=connect_exec(&p,g,zero.last,zero_check)
    _=connect_value(&p,g,zero.rows[0],0,zero_check,0); _=connect_value(&p,g,zero.rows[1],0,zero_check,1)

    count:=declaration_demo_stores(&p,g,[]string{"count"},[]string{"int"},[]string{"6"},":",{1000,0})
    _=connect_exec(&p,g,zero_check,count.first)
    initial:=declaration_demo_stores(&p,g,[]string{"left","right"},[]string{"int","int"},[]string{"","9"},":=",{1340,0})
    _=connect_exec(&p,g,count.last,initial.first); _=connect_value(&p,g,count.first,0,initial.first,0)
    mixed:=declaration_demo_stores(&p,g,[]string{"label","code"},[]string{"string","int"},[]string{"initial","3"},":=",{2020,0})
    _=connect_exec(&p,g,initial.last,mixed.first)
    mixed_params:=[2]Parameter{{name="label",type_name="string"},{name="code",type_name="int"}}
    initial_check:=create_call(&p,g,g.root_scope,{2700,0},0,"verify_initial",mixed_params[:],nil)
    _=connect_exec(&p,g,mixed.last,initial_check)
    _=connect_value(&p,g,mixed.rows[0],0,initial_check,0); _=connect_value(&p,g,mixed.rows[1],0,initial_check,1)

    mixed_update:=declaration_demo_stores(&p,g,[]string{"label","code"},[]string{"string","int"},[]string{"variable demo",""},"=",{3040,0})
    _=connect_exec(&p,g,initial_check,mixed_update.first)
    code_read:=declaration_demo_read(&p,g,"code","int",mixed.rows[1],{2800,330})
    count_read:=declaration_demo_read(&p,g,"count","int",count.first,{2800,520})
    code_add:=create_node(&p,g,.Add,g.root_scope,{3140,350},"int")
    _=connect_value(&p,g,code_read,0,code_add,0); _=connect_value(&p,g,count_read,0,code_add,1)
    _=connect_value(&p,g,code_add,0,mixed_update.rows[1],0)

    set_pair:=declaration_demo_stores(&p,g,[]string{"a","b"},[]string{"int","int"},nil,"=",{3720,0})
    _=connect_exec(&p,g,mixed_update.last,set_pair.first)
    _=connect_value(&p,g,initial.rows[0],0,set_pair.rows[0],0); _=connect_value(&p,g,initial.rows[1],0,set_pair.rows[1],0)
    swap:=declaration_demo_stores(&p,g,[]string{"a","b"},[]string{"int","int"},nil,"=",{4400,0})
    _=connect_exec(&p,g,set_pair.last,swap.first)
    b_read:=declaration_demo_read(&p,g,"b","int",zero.rows[1],{4100,330})
    a_read:=declaration_demo_read(&p,g,"a","int",zero.rows[0],{4100,520})
    _=connect_value(&p,g,b_read,0,swap.rows[0],0); _=connect_value(&p,g,a_read,0,swap.rows[1],0)

    count_update:=declaration_demo_stores(&p,g,[]string{"count"},[]string{"int"},nil,"=",{5080,0})
    _=connect_exec(&p,g,swap.last,count_update.first)
    doubled_a:=create_node(&p,g,.Multiply,g.root_scope,{4440,810},"int")
    for &input in node_by_id(g,doubled_a).inputs { if input.name=="b" { input.has_default=true; input.default_value="2" } }
    add_count:=create_node(&p,g,.Add,g.root_scope,{4750,570},"int")
    subtract_b:=create_node(&p,g,.Subtract,g.root_scope,{5050,350},"int")
    // Reusing these Read nodes exercises reads at two different execution points:
    // the swap consumes pre-assignment values; this arithmetic consumes the new ones.
    _=connect_value(&p,g,a_read,0,doubled_a,0); _=connect_value(&p,g,count_read,0,add_count,0)
    _=connect_value(&p,g,doubled_a,0,add_count,1); _=connect_value(&p,g,add_count,0,subtract_b,0)
    _=connect_value(&p,g,b_read,0,subtract_b,1); _=connect_value(&p,g,subtract_b,0,count_update.first,0)

    derive:=graph_by_id(&p,derive_id)
    derive_call:=create_call(&p,g,g.root_scope,{5420,0},derive_id,derive.name,derive.params[:],derive.results[:])
    _=connect_exec(&p,g,count_update.last,derive_call); _=connect_value(&p,g,count_update.first,0,derive_call,0)
    derived:=declaration_demo_stores(&p,g,[]string{"doubled","remainder"},[]string{"int","int"},nil,":=",{5760,0})
    _=connect_exec(&p,g,derive_call,derived.first)
    _=connect_value(&p,g,derive_call,0,derived.rows[0],0); _=connect_value(&p,g,derive_call,1,derived.rows[1],0)
    // Keep result Stores visible when opening the demo, so the statement mode
    // and the conversion to a multi-result declaration can be inspected.
    node_by_id(g,derive_call).stores_expanded=true
    blend:=graph_by_id(&p,blend_id)
    blend_call:=create_call(&p,g,g.root_scope,{6440,0},blend_id,blend.name,blend.params[:],blend.results[:])
    _=connect_exec(&p,g,derived.last,blend_call)
    _=connect_value(&p,g,derived.rows[0],0,blend_call,0); _=connect_value(&p,g,derived.rows[1],0,blend_call,1)
    blended:=declaration_demo_stores(&p,g,[]string{"sum","difference"},[]string{"int","int"},nil,":",{6780,0})
    _=connect_exec(&p,g,blend_call,blended.first)
    _=connect_value(&p,g,blend_call,0,blended.rows[0],0); _=connect_value(&p,g,blend_call,1,blended.rows[1],0)
    node_by_id(g,blend_call).stores_expanded=true

    verify_params:=[11]Parameter{
        {name="a",type_name="int"},{name="b",type_name="int"},{name="count",type_name="int"},
        {name="left",type_name="int"},{name="right",type_name="int"},
        {name="doubled",type_name="int"},{name="remainder",type_name="int"},
        {name="sum",type_name="int"},{name="difference",type_name="int"},
        {name="label",type_name="string"},{name="code",type_name="int"},
    }
    verify:=create_call(&p,g,g.root_scope,{7480,0},0,"verify_results",verify_params[:],nil)
    _=connect_exec(&p,g,blended.last,verify)
    inputs:=[11]Id{zero.rows[0],zero.rows[1],count.first,initial.rows[0],initial.rows[1],derived.rows[0],derived.rows[1],blended.rows[0],blended.rows[1],mixed.rows[0],mixed.rows[1]}
    for id,i in inputs { _=connect_value(&p,g,id,0,verify,i) }
    p.workspace.active_graph=main_id
    g.zoom=0.5; g.pan={220,180}
    delete(zero.rows); delete(count.rows); delete(initial.rows); delete(mixed.rows)
    delete(mixed_update.rows); delete(set_pair.rows); delete(swap.rows); delete(count_update.rows)
    delete(derived.rows); delete(blended.rows)
    return p
}

VARIABLE_DECLARATION_DEMO_HELPERS :: `package main

import "core:fmt"

verify_zero :: proc(a, b: int) {
    assert(a == 0 && b == 0, "typed declarations must start at zero")
    fmt.printf("zero initialization: a=%d b=%d\n", a, b)
}

verify_initial :: proc(label: string, code: int) {
    assert(label == "initial" && code == 3, "mixed inferred declaration changed its values")
}

verify_results :: proc(a, b, count, left, right, doubled, remainder, sum, difference: int, label: string, code: int) {
    assert(left == 6 && right == 9, "inferred declaration did not preserve its initial values")
    assert(a == 9 && b == 6, "multi assignment must evaluate both RHS values before writing")
    assert(count == 18, "arithmetic must read the values after the swap")
    assert(doubled == 36 && remainder == 14, "first procedure results were swapped or dropped")
    assert(sum == 50 && difference == 22, "second procedure results were swapped or dropped")
    assert(label == "variable demo" && code == 9, "heterogeneous assignment lost a value or type")
    fmt.printf("variables: a=%d b=%d count=%d doubled=%d remainder=%d sum=%d difference=%d label=%s code=%d\n", a, b, count, doubled, remainder, sum, difference, label, code)
    fmt.println("all variable declaration and assignment checks passed")
}
`

VARIABLE_DECLARATION_DEMO_README :: `# Variable declarations and assignment demo

This project starts as authored nodes. Open this directory in Odviser and select **main**. Select a Store or Declare and open the N sidebar to inspect its grouped rows and statement mode. **Generate** converts those nodes into odviser_generated.odin; the JSON project is in .odviser/project.json. The .map.json alongside generated source identifies the node responsible for each generated line. helpers.odin contains concrete runtime verifiers, while all three demo procedures are generated from nodes.

The main procedure covers typed zero initialization (a, b: int), a typed initializer (count: int = 6), inferred integer and heterogeneous string/integer declarations, ordinary and heterogeneous multiple assignments, an atomic swap (a, b = b, a), and arithmetic that reads the variables after the swap. Two generated procedures return pairs, captured using inferred and explicitly typed declarations. These operations expose swapped sockets, sequential instead of simultaneous writes, lost types, incorrectly timed Reads, and missing call results.

Run using Odviser's **Run** button, or compile from this directory with the installed Odin compiler. Keep the compiler output under Odviser/build when testing from the command line:

    odin build . -out:../../build/variable-declarations-demo.exe
    ../../build/variable-declarations-demo.exe

Expected output:

    zero initialization: a=0 b=0
    variables: a=9 b=6 count=18 doubled=36 remainder=14 sum=50 difference=22 label=variable demo code=9
    all variable declaration and assignment checks passed

Every expected value is asserted by a concrete Odin helper. A failed conversion therefore exits with an assertion failure instead of only displaying plausible output. The directory is temporarily ignored locally while this feature is developed and can be committed as a fixture later.

Reference: https://odin-lang.org/docs/overview/#variable-declarations and https://odin-lang.org/docs/overview/#assignment-statements
`

create_variable_declaration_demo_files :: proc(root:string,p:^Project) -> string {
    if err:=validate_plain_path(root); err!="" { return err }
    generated_path:=join_path(root,"odviser_generated.odin")
    for path in ([]string{project_path(root),join_path(root,"helpers.odin"),join_path(root,"README.md"),generated_path,cat(generated_path,".map.json")}) {
        if os.exists(path) { return "Variable declaration demo destination contains existing files; it was left intact" }
        if err:=validate_plain_path(path); err!="" { return err }
    }
    demo:=variable_declaration_demo_project()
    files,diagnostics:=generate(&demo,root)
    for diagnostic in diagnostics { if !diagnostic.warning { return fmt.aprintf("Cannot generate variable declaration demo: %s",diagnostic.message) } }
    if err:=os.make_directory_all(root); err!=nil && !os.is_directory(root) { return fmt.aprintf("Cannot create demo directory: %v",err) }
    if err:=os.write_entire_file(join_path(root,"helpers.odin"),VARIABLE_DECLARATION_DEMO_HELPERS); err!=nil { return fmt.aprintf("Cannot write demo helpers: %v",err) }
    if err:=os.write_entire_file(join_path(root,"README.md"),VARIABLE_DECLARATION_DEMO_README); err!=nil { return fmt.aprintf("Cannot write demo README: %v",err) }
    if err:=write_generated(root,&demo,files[:]); err!="" { return err }
    p^=demo
    return ""
}
