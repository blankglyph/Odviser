package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    @test
    memory_rows_survive_reindex_only :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=memory_cache_test_workspace(t)
        if !testing.expect(t,os.make_directory_all(root)==nil) { return }
        path:=e.join_path(root,"main.odin")
        common :: "package fixture\nkeep :: proc(n:int) -> int { p:=new(int); defer free(p); p^=n; return p^ }\n"
        before :: common+"change :: proc() { p:=new(int); free(p) }\n"
        after :: common+"change :: proc() { p:=new(int); p^ = 42 }\n"
        testing.expect(t,os.write_entire_file(path,before)==nil)
        a:=path_test_editor(root,ready=false)
        a.project=e.new_project(); a.catalog=nil; a.explore_only=true; a.local_root=root
        mem.dynamic_arena_init(&a.session_arena)
        defer {
            path_test_close(a); e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store)
            clear_editor_history(a); release_document_arena(a)
            mem.dynamic_arena_destroy(&a.session_arena); delete(a.status_owned,runtime.heap_allocator())
        }
        v:=&a.cleanup_review
        refresh_index(a)
        await_reindexed_memory(t,a)
        if !testing.expect(t,v.ready && v.rows.links>0 && len(v.overview.allocations)==2) { return }
        testing.expect_value(t,v.overview.allocations[1].fate,e.Memory_Fate.Released)
        for updated,i in ([]string{after,before,after}) {
            testing.expect(t,os.write_entire_file(path,updated)==nil)
            refresh_index(a)
            testing.expect(t,!v.ready && v.rows.links>0)
            await_reindexed_memory(t,a)
            if !testing.expect(t,v.ready && !v.cache_hit && len(v.overview.allocations)==2) { return }
            testing.expect(t,v.rows.shared_forward>0 && v.rows.shared_backward>0)
            when e.MEMORY_CONTRIBUTIONS && e.MEMORY_LEAVES && !e.MEMORY_GROUPS && !e.VERIFY_LEAVES {
                testing.expect_value(t,v.rows.attached,1)
            }
            testing.expect_value(t,v.overview.allocations[0].fate,e.Memory_Fate.Released)
            testing.expect_value(t,v.overview.allocations[1].fate,e.Memory_Fate.Released if i==1 else e.Memory_Fate.Unreleased)
        }
        dismiss_cleanup_review(v)
        testing.expect(t,len(v.rows.pages[0])==0 && len(v.rows.pages[1])==0 && len(v.rows.producers)==0 && v.rows.arena==nil)
    }
}
