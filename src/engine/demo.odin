package engine

import "core:os"

demo_project :: proc() -> Project {
    p:=new_project()
    double_id:=create_graph(&p,"double_value",".","main")
    double:=graph_by_id(&p,double_id)
    append(&double.params,Parameter{id=new_id(&p),name="x",type_name="i32"})
    append(&double.results,Parameter{id=new_id(&p),name="result",type_name="i32"}); sync_signature(&p,double_id)
    two:=create_node(&p,double,.Literal,double.root_scope,{-300,180}); node_by_id(double,two).value="2"
    mul:=create_node(&p,double,.Multiply,double.root_scope,{20,80})
    ret:=create_node(&p,double,.Return,double.root_scope,{360,0})
    entry:=scope_by_id(double,double.root_scope).entry
    _=connect_value(&p,double,entry,0,mul,0); _=connect_value(&p,double,two,0,mul,1); _=connect_value(&p,double,mul,0,ret,0); _=connect_exec(&p,double,entry,ret)
    main_id:=create_graph(&p,"main",".","main"); main_graph:=graph_by_id(&p,main_id); double=graph_by_id(&p,double_id)
    call:=create_call(&p,main_graph,main_graph.root_scope,{10,0},double_id,double.name,double.params[:],double.results[:])
    literal:=create_node(&p,main_graph,.Literal,main_graph.root_scope,{-320,180}); node_by_id(main_graph,literal).value="21"
    args:=[1]Parameter{{name="value",type_name="i32"}}
    print_node:=create_call(&p,main_graph,main_graph.root_scope,{350,0},0,"print_value",args[:],nil)
    entry=scope_by_id(main_graph,main_graph.root_scope).entry
    _=connect_exec(&p,main_graph,entry,call); _=connect_exec(&p,main_graph,call,print_node)
    _=connect_value(&p,main_graph,literal,0,call,0); _=connect_value(&p,main_graph,call,0,print_node,0)
    return p
}
create_demo_files :: proc(root:string,p:^Project) -> string {
    if os.exists(join_path(root,"helpers.odin")) || os.exists(project_path(root)) { return "Demo destination already contains a project; it was left intact" }
    _=os.make_directory_all(root)
    text:="package main\n\nimport \"core:fmt\"\n\nVector :: struct { x, y: f32 }\nMode :: enum { Idle, Active }\n\nprint_value :: proc(value: i32) { fmt.println(value) }\n\n// The deferred print runs when either return exits the procedure.\nexample_source :: proc(value: i32) -> i32 {\n    defer fmt.println(\"finished\")\n    if value > 0 { return value * 2 }\n    return 0\n}\n"
    if err:=os.write_entire_file(join_path(root,"helpers.odin"),text); err!=nil { return "Cannot write demo source" }
    p^=demo_project(); return save_project(root,p)
}
