package main

import "core:mem"
import "core:os"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    @test
    source_guard_skips_only_root_metadata_directory_creation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for mixed in ([2]bool{false,true}) {
            root:=test_project_path(t)
            child:=e.join_path(root,"child")
            if !testing.expect(t,os.make_directory_all(child)==nil) { return }
            guard:e.Source_Guard
            defer e.destroy_source_guard(&guard)
            config:=e.Config{odin_root=ODIN_ROOT}
            e.begin_source_guard(&guard,root,&config)
            _=e.count_changed_sources(root,&config,nil,verify_content=true,guard=&guard)
            if !testing.expect(t,guard.opened && !guard.incomplete) { return }
            if !testing.expect(t,os.make_directory_all(e.metadata_dir(root))==nil) { return }
            if mixed {
                // Both events are queued before the first read.
                testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package fixture\n")==nil)
            }
            testing.expect_value(t,e.guard_changed(&guard),mixed)
            testing.expect(t,os.make_directory_all(e.metadata_dir(child))==nil)
            testing.expect(t,e.guard_changed(&guard),"A nested directory is not the project metadata directory")
        }
    }
}
