package acceptance

import "core:hash"
import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"

@test
exploration_workspace_keeps_source_read_only :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    source:=test_root(t,"read-only-source")
    file:=e.join_path(source,"main.odin"); text:="package demo\nValue :: struct { count:i32 }\nmain :: proc() {}\n"
    testing.expect(t,os.write_entire_file(file,text)==nil)
    before,_:=os.read_entire_file(file,context.allocator)
    p:=e.new_project(); e.annotation(&p,"demo::main").notes="Inspect caller relationships"
    testing.expect(t,e.save_exploration_project(source,&p)=="")
    loaded,err:=e.load_project(source)
    testing.expect(t,err=="" && loaded.exploration_source=="." && loaded.annotations[0].notes=="Inspect caller relationships")
    config:=e.Config{}; _=e.build_catalog(source,&config)
    testing.expect(t,e.save_project(source,&p)!="")
    testing.expect(t,e.write_generated(source,&p,[]e.Generated_File{{path=e.join_path(source,"generated.odin"),content="package demo\n"}})!="")
    after,_:=os.read_entire_file(file,context.allocator)
    testing.expect(t,hash.fnv64a(before)==hash.fnv64a(after))
    testing.expect(t,!os.exists(e.join_path(source,"generated.odin")))
    authored_root:=test_root(t,"authored-and-explored")
    authored:=e.new_project(); testing.expect(t,e.save_project(authored_root,&authored)=="")
    original,_:=os.read_entire_file(e.project_path(authored_root),context.allocator)
    testing.expect(t,e.save_exploration_project(authored_root,&p)=="")
    after_exploration,_:=os.read_entire_file(e.project_path(authored_root),context.allocator)
    testing.expect(t,string(original)==string(after_exploration) && os.exists(e.join_path(e.metadata_dir(authored_root),"layout.json")))
}

@test
exploration_workspace_leaves_older_project_files_untouched :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"older-project-file")
    // Older versions recorded an absolute source path, possibly from before a move.
    older:=e.new_project(); older.exploration_source=e.join_path(test_root(t,"moved-from"),"source")
    if !testing.expect(t,e.write_project_file(e.project_path(root),&older)=="") { return }
    original,_:=os.read_entire_file(e.project_path(root),context.allocator)
    sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
    testing.expect(t,e.same_path(e.exploration_project_path(root),sidecar))
    p:=e.new_project(); testing.expect(t,e.save_exploration_project(root,&p)=="")
    after,_:=os.read_entire_file(e.project_path(root),context.allocator)
    testing.expect(t,string(original)==string(after) && os.exists(sidecar))
}

@test
exploration_workspace_rejects_link_redirects :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    source:=test_root(t,"link-source"); workspace:=test_root(t,"link-workspace")
    link:=e.join_path(workspace,"redirect")
    // Windows can require the user's Developer Mode for symbolic-link creation.
    // When supported, verify both ancestor and final-file redirects are rejected.
    if os.symlink(source,link)==nil {
        testing.expect(t,e.validate_project_metadata(link)!="")
        testing.expect(t,!os.exists(e.join_path(source,"metadata")))
    }
    original:=e.join_path(source,"original.json"); testing.expect(t,os.write_entire_file(original,"keep source intact")==nil)
    _=os.make_directory_all(e.join_path(workspace,".odviser"))
    if os.symlink(original,e.project_path(workspace))==nil {
        p:=e.new_project(); testing.expect(t,e.save_exploration_project(workspace,&p)!="")
        after,_:=os.read_entire_file(original,context.allocator); testing.expect(t,string(after)=="keep source intact")
    }
    catalog:=e.join_path(e.metadata_dir(workspace),"catalog.json")
    if os.symlink(original,catalog)==nil {
        testing.expect(t,e.write_metadata_file(catalog,[]u8{'m','a','p'})!="")
        after,_:=os.read_entire_file(original,context.allocator); testing.expect(t,string(after)=="keep source intact")
    }
}
