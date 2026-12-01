package acceptance

import "core:hash"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
source_containers_and_empty_catalog :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    local:=e.absolute_path("."); root:=test_root("source-containers"); p:=e.new_project()
    c:=e.build_catalog(root,&p.config)
    testing.expect(t,len(c.entries)==0 && len(c.directories)==1 && c.directories[0]==e.canonical_path(root))
    folder,err:=e.create_source_container(local,root,root,"empty café","",.Directory,&p)
    testing.expect(t,err=="" && os.is_directory(folder))
    path,path_error:=e.create_source_container(local,root,folder,"main","main",.File,&p)
    testing.expect(t,path_error=="" && strings.has_suffix(path,"main.odin"))
    bytes,_:=os.read_entire_file(path,context.allocator); before:=hash.fnv64a(bytes)
    _,err=e.create_source_container(local,root,folder,"main.odin","main",.File,&p)
    testing.expect(t,err!="","File creation is exclusive")
    _,err=e.create_source_container(local,root,folder,"","main",.File,&p); testing.expect(t,err!="")
    _,err=e.create_source_container(local,root,folder,"other","wrong_package",.File,&p); testing.expect(t,err!="" && !os.exists(e.join_path(folder,"other.odin")))
    _,err=e.create_source_container(local,root,folder,"../escaped","main",.File,&p)
    testing.expect(t,err!="","Child names cannot escape the selected directory")
    _,err=e.create_source_container(local,root,e.join_path(root,".."),"escaped","main",.File,&p)
    testing.expect(t,err!="","Creation cannot leave the project")
    p.exploration_source=root
    _,err=e.create_source_container(local,root,folder,"read-only","main",.File,&p)
    testing.expect(t,err!="" && !os.exists(e.join_path(folder,"read-only.odin")))
    p.exploration_source=""
    _,err=e.append_source_declaration(local,root,path,"Broken :: struct {","Broken",&p)
    testing.expect(t,err!="","Invalid declarations never change the file")
    bytes,_=os.read_entire_file(path,context.allocator); testing.expect(t,hash.fnv64a(bytes)==before)
    c=e.build_catalog(root,&p.config)
    testing.expect(t,len(c.directories)==2 && len(c.files)==1 && c.files[0].pkg_name=="main","Empty folders and declaration-free files are indexed")
    _,err=e.append_source_declaration(local,root,path,"Value :: struct { count: i32 }","Value",&p); testing.expect(t,err=="")
    _,err=e.append_source_declaration(local,root,path,"Value :: 1","Value",&p); testing.expect(t,err!="","Package names cannot collide")
    _,err=e.append_source_declaration(local,root,path,"Value :: 1","",&p); testing.expect(t,err!="","Custom declarations retain collision checks")
    _,err=e.append_source_declaration(local,root,path,"import \"core:fmt\"","",&p); testing.expect(t,err=="")
    _,err=e.append_source_declaration(local,root,path,"import fmt \"core:fmt\"","",&p); testing.expect(t,err!="","Default and explicit import aliases cannot collide")
    _,err=e.append_source_declaration(local,root,path,"foreign import c \"system:c\"","c",&p); testing.expect(t,err=="")
    _,err=e.append_source_declaration(local,root,path,"foreign import c \"system:c\"","c",&p); testing.expect(t,err!="")
}

@test
file_procedures_preserve_source_and_conflicts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    local:=e.absolute_path("."); root:=test_root("file-procedures"); p:=e.new_project(); path:=e.join_path(root,"main.odin")
    original:="package main\r\n\r\nimport \"core:fmt\"\r\n\r\n// Keep this spelling.\r\nExisting :: struct { value: i32 }\r\n"
    testing.expect(t,os.write_entire_file(path,original)==nil)
    id:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,id); g.source_file="main.odin"
    call:=e.create_call(&p,g,g.root_scope,{0,0},0,"println",[]e.Parameter{{name="value",type_name="i32"}},nil,"core:fmt","fmt")
    e.node_by_id(g,call).inputs[1].has_default=true; e.node_by_id(g,call).inputs[1].default_value="1"
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,call)=="")
    files,diagnostics:=e.generate(&p,root)
    testing.expect(t,len(diagnostics)==0 && len(files)==1 && files[0].path==path)
    testing.expect(t,strings.has_prefix(files[0].content,original) && strings.count(files[0].content,"core:fmt")==1,"Manual imports and source bytes survive generation")
    testing.expect(t,e.write_generated(root,&p,files[:])=="")
    _,err:=e.append_source_declaration(local,root,path,"Extra :: 7","Extra",&p); testing.expect(t,err=="")
    files,diagnostics=e.generate(&p,root); testing.expect(t,len(diagnostics)==0 && strings.contains(files[0].content,"Extra :: 7"))
    testing.expect(t,e.write_generated(root,&p,files[:])=="")
    loaded,load_error:=e.load_project(root); testing.expect(t,load_error=="" && loaded.graphs[0].source_file=="main.odin")
    for mapping in files[0].mappings { testing.expect(t,mapping.file==path && mapping.line>strings.count(original,"\n")) }
    edited:=e.cat(files[0].content,"// External edit\n"); testing.expect(t,os.write_entire_file(path,edited)==nil)
    files,diagnostics=e.generate(&p,root); testing.expect(t,len(diagnostics)==0)
    testing.expect(t,e.write_generated(root,&p,files[:])!="","External edits retain the existing generation conflict protection")
    bytes,_:=os.read_entire_file(path,context.allocator); testing.expect(t,string(bytes)==edited)
    testing.expect(t,os.write_entire_file(path,original)==nil)
    files,diagnostics=e.generate(&p,root); testing.expect(t,len(diagnostics)==0 && e.write_generated(root,&p,files[:])!="","Removing markers cannot bypass a tracked file's conflict protection")
    testing.expect(t,os.write_entire_file(path,"package main\n"+e.SOURCE_GRAPH_BEGIN+"\n")==nil)
    _,diagnostics=e.generate(&p,root); testing.expect(t,len(diagnostics)>0,"Broken ownership markers block generation")
}

@test
procedures_generate_into_separate_selected_files :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root("procedure-files"); p:=e.new_project()
    for target,index in ([]string{"first.odin","second.odin"}) {
        path:=e.join_path(root,target); testing.expect(t,os.write_entire_file(path,"package main\n")==nil)
        name:="first"; if index==1 { name="second" }
        id:=e.create_graph(&p,name,".","main"); e.graph_by_id(&p,id).source_file=target
    }
    files,diagnostics:=e.generate(&p,root); testing.expect(t,len(diagnostics)==0 && len(files)==2)
    testing.expect(t,strings.contains(files[0].content,"first :: proc") && !strings.contains(files[0].content,"second :: proc"))
    testing.expect(t,strings.contains(files[1].content,"second :: proc") && !strings.contains(files[1].content,"first :: proc"))
    testing.expect(t,e.write_generated(root,&p,files[:])=="")
    files,diagnostics=e.generate(&p,root,e.join_path(root,"second.odin")); testing.expect(t,len(diagnostics)==0 && len(files)==1)
    p.graphs[1].name="first"; _,diagnostics=e.generate(&p,root); testing.expect(t,len(diagnostics)>0,"Distinct files still share a package declaration namespace")
}
