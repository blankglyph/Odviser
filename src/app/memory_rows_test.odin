package main

import "base:runtime"
import "core:mem"
import "core:fmt"
import "core:os"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    @test
    memory_rows_switch_and_supersede :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        roots:=[2]string{e.join_path(home,"small"),e.join_path(home,"large")}
        for root in roots { testing.expect(t,os.make_directory_all(root)==nil) }
        a:^Editor
        defer { if a!=nil { switch_test_close(a) } }
        for i in 0..<16 {
            root:=roots[i%2]
            count:=1 if i%2==0 else 96
            source:="package fixture\n"
            for j in 0..<count {
                source=e.cat(source,fmt.aprintf("run_%d_%d",i,j)," :: proc() { p:=new(int); free(p) }\n")
            }
            testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),source)==nil)
            if a==nil { a=switch_test_open(t,home,root) }
            else if !testing.expect(t,open_project_directory(a,root)) { return }
            v:=&a.cleanup_review
            await_reindexed_memory(t,a)
            if !testing.expect(t,v.ready && len(v.overview.allocations)==count) { return }
            testing.expect(t,v.rows.frozen && v.rows.shared_links==0)
            if i%3==0 {
                dismiss_cleanup_review(v)
                prepare_cleanup_review(a)
                testing.expect(t,v.pending!=nil)
            }
        }
    }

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
        for i in 0..<24 {
            updated:=after if i%2==0 else before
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
            testing.expect_value(t,v.overview.allocations[1].fate,e.Memory_Fate.Released if i%2==1 else e.Memory_Fate.Unreleased)
        }
        dismiss_cleanup_review(v)
        testing.expect(t,len(v.rows.pages[0])==0 && len(v.rows.pages[1])==0 && len(v.rows.producers)==0 && v.rows.arena==nil)
    }
}
