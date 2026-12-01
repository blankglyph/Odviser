package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import "core:time"
import e "../engine"

when ODIN_TEST {
    @test
    refresh_reuses_trees_and_can_open_one_body_before_full_syntax :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=new(Editor); a.local_root=e.absolute_path(".")
        a.root=e.join_path(a.local_root,"build","index-cache-editor-tests",fmt.aprintf("syntax-%d-%d",os.get_pid(),time.now()._nsec))
        a.workspace_root=a.root; a.project=e.new_project(); a.project.config.odin_root=""
        testing.expect(t,os.make_directory_all(a.root)==nil)
        caller:=e.join_path(a.root,"caller.odin"); callee:=e.join_path(a.root,"api.odin"); other:=e.join_path(a.root,"other.odin")
        testing.expect(t,os.write_entire_file(caller,"package fixture\nmain :: proc() -> int { return get().value }\n")==nil)
        testing.expect(t,os.write_entire_file(callee,"package fixture\nItem :: struct { value:int }\nget :: proc() -> Item { return {} }\n")==nil)
        testing.expect(t,os.write_entire_file(other,"package fixture\nunused :: 1\n")==nil)
        mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        a.selection=make(map[e.Id]bool); a.canvas={0,0,800,600}; a.view_mode=.Source
        defer { e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store); delete(a.status_owned,runtime.heap_allocator()) }
        refresh_index(a); index_cache_test_service(t,a)
        key:=e.cat(e.canonical_path(a.root),"::main")
        entry:=e.catalog_entry(a.catalog,key); if !testing.expect(t,entry!=nil && entry.body!=nil) { return }
        a.view_mode=.VisualCode; open_body(a,entry); original,_:=json.marshal(a.view)
        // Reopen with an empty memory cache, retaining the on-disk index.
        a.view_mode=.Source; a.viewing=false; a.catalog=nil; e.destroy_job(a.index_job); a.index_job=nil; e.destroy_syntax_store(&a.syntax_store)
        refresh_index(a)
        for !e.job_done(a.index_job) { time.sleep(time.Millisecond) }; service_index_job(a)
        testing.expect(t,len(a.catalog.pending_syntax)==3 && len(a.syntax_store.files)==0)
        catalog_progress:=e.job_index_progress(a.index_job)
        testing.expect(t,catalog_progress.stage==.Ready && !catalog_progress.full_syntax_pass && catalog_progress.completed==3 && catalog_progress.total==3)
        entry=e.catalog_entry(a.catalog,key); a.view_mode=.VisualCode; open_body(a,entry)
        actual,_:=json.marshal(a.view)
        testing.expect(t,string(actual)==string(original) && a.body_entry_key==key && a.catalog.syntax_pending)
        testing.expect(t,len(a.syntax_store.files)==2 && len(a.catalog.pending_syntax)==1,"opening main also resolves its external type and callee")
        _=request_project_syntax(a)
        // Navigation can race the background request for this same file.
        testing.expect(t,e.ensure_entry_syntax(a.catalog,e.catalog_entry(a.catalog,e.cat(e.canonical_path(a.root),"::unused"))))
        index_cache_test_service(t,a)
        syntax_progress:=e.job_index_progress(a.index_job)
        testing.expect(t,syntax_progress.stage==.Ready && syntax_progress.full_syntax_pass && syntax_progress.completed==1 && syntax_progress.total==1)
        caller_body:=entry.body
        other_tree:=a.syntax_store.files[other]
        old_api:=a.syntax_store.files[callee]
        info,_:=os.stat(callee,context.allocator)
        testing.expect(t,os.write_entire_file(callee,"package fixture\nItem :: struct { value:i32 }\nget :: proc() -> Item { return {} }\n")==nil)
        testing.expect(t,os.chtimes(callee,info.access_time,info.modification_time)==nil)
        a.view_mode=.Source
        refresh_index(a); index_cache_test_service(t,a)
        testing.expect(t,len(a.index_job.syntax.files)==0 && len(a.catalog.pending_syntax)==0)
        testing.expect(t,e.catalog_entry(a.catalog,key).body==caller_body && a.syntax_store.files[callee]!=old_api)
        unchanged:=e.catalog_entry(a.catalog,e.cat(e.canonical_path(a.root),"::unused"))
        testing.expect(t,other_tree!=nil && a.syntax_store.files[other]==other_tree && unchanged.file==other_tree.file)
        fresh:=e.build_catalog(a.root,&a.project.config); expected,_:=json.marshal(e.body_projection(e.catalog_entry(&fresh,key),&fresh))
        refreshed,_:=json.marshal(e.body_projection(e.catalog_entry(a.catalog,key),a.catalog))
        testing.expect(t,string(expected)==string(refreshed))
        testing.expect(t,os.remove(other)==nil)
        refresh_index(a); index_cache_test_service(t,a)
        testing.expect(t,len(a.syntax_store.files)==2 && other not_in a.syntax_store.files)
        // A retained AST still goes through reference invalidation when a
        // different file removes the symbol it calls.
        testing.expect(t,os.write_entire_file(callee,"package fixture\nItem :: struct { value:i32 }\n")==nil)
        refresh_index(a); index_cache_test_service(t,a)
        caller_again:=e.catalog_entry(a.catalog,key)
        testing.expect(t,caller_again.body==caller_body)
        unresolved:=false
        for rel in a.catalog.relations {
            if rel.from_key==key && rel.kind==.Call && rel.label=="get" { unresolved=rel.unresolved }
        }
        testing.expect(t,unresolved,"the retained caller must see the removed function")
    }

    index_cache_test_service :: proc(t:^testing.T,a:^Editor) {
        for _ in 0..<2000 {
            service_index_job(a)
            if a.catalog!=nil && !a.catalog.syntax_pending && e.job_done(a.index_job) { return }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,false,"index job did not finish")
    }

    @(test)
    editor_installs_cached_catalog_and_attaches_syntax :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=e.join_path(e.absolute_path("build"),"index-cache-editor-tests",fmt.aprintf("project-%d-%d",os.get_pid(),time.now()._nsec))
        if !testing.expect(t,os.make_directory_all(root)==nil) { return }
        for i in 0..<12 {
            text:=fmt.tprintf("package fixture\nf_%02d :: proc() -> int {{ return %d }}\n",i,i)
            testing.expect(t,os.write_entire_file(e.join_path(root,fmt.tprintf("f_%02d.odin",i)),transmute([]u8)text)==nil)
        }
        a:=new(Editor)
        defer delete(a.status_owned,runtime.heap_allocator())
        a.local_root=e.absolute_path("."); a.root=root; a.workspace_root=root; a.view_mode=.Source; a.catalog_selected_index=-1
        cache:=editor_index_cache_path(a)
        testing.expect(t,cache==e.index_cache_path(root),"authored projects inside Odviser keep the cache in their .odviser folder")

        a.index_job=e.start_job(.Index,root,a.project.config,cache_path=cache)
        index_cache_test_service(t,a)
        testing.expect(t,os.exists(cache) && len(a.index_job.syntax.files)==0,"first index parses everything and writes the cache")
        a.catalog=nil; e.destroy_job(a.index_job)

        a.index_job=e.start_job(.Index,root,a.project.config,cache_path=cache); defer e.destroy_job(a.index_job)
        index_cache_test_service(t,a)
        testing.expect_value(t,len(a.index_job.syntax.files),12)
        bodies:=0
        for entry in a.catalog.entries { if entry.kind==.Procedure && entry.body!=nil && entry.file!=nil && len(entry.file.decls)>0 { bodies+=1 } }
        testing.expect_value(t,bodies,12)

        // The procedure signature is navigable even while the job is parsing bodies.
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        a.view_mode=.VisualCode; a.canvas={0,0,800,600}
        a.catalog.syntax_pending=true; open_procedure_root(a,&a.catalog.entries[0])
        testing.expect(t,procedure_root_view(a) && !a.syntax_retry && len(a.view.nodes)==1)

        // Syntax-dependent requests are remembered.
        a.catalog.syntax_pending=true
        testing.expect(t,wait_for_catalog_syntax(a,&a.catalog.entries[0]) && a.syntax_retry && a.syntax_retry_entry==0)
        testing.expect(t,!catalog_syntax_ready(a))
        a.catalog.syntax_pending=false; a.syntax_retry=false
        testing.expect(t,!wait_for_catalog_syntax(a,&a.catalog.entries[0]) && catalog_syntax_ready(a))

        // Protected and unsaveable locations never get a cache.
        a.protected_project=true; testing.expect(t,editor_index_cache_path(a)=="")
        a.protected_project=false; a.workspace_root=e.absolute_path(e.join_path("..","elsewhere")); testing.expect(t,editor_index_cache_path(a)=="")
        a.catalog=nil
    }
}
