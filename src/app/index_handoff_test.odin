package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    handoff_fixture :: proc(t:^testing.T) -> (^Editor,string) {
        home:=test_project_path(t)
        root:=e.join_path(home,"fixture")
        path:=e.join_path(root,"main.odin")
        testing.expect(t,os.make_directory_all(root)==nil)
        testing.expect(t,os.write_entire_file(path,"package demo\nfirst :: proc() { p:=new(int); free(p) }\n")==nil)
        return switch_test_open(t,home,root),path
    }

    // Same size and timestamp. Neither an mtime gate nor a size comparison
    // can detect this edit. The original directory still exists throughout.
    handoff_edit :: proc(t:^testing.T,path:string) {
        info,err:=os.stat(path,context.temp_allocator)
        testing.expect(t,err==nil)
        testing.expect(t,os.write_entire_file(path,"package demo\nother :: proc() { p:=new(int); _ = p   }\n")==nil)
        testing.expect(t,os.chtimes(path,info.access_time,info.modification_time)==nil)
    }

    expect_handoff_edit :: proc(t:^testing.T,a:^Editor) {
        await_reindexed_memory(t,a)
        if !testing.expect(t,a.catalog!=nil && a.cleanup_review.ready) { return }
        testing.expect(t,e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::first"))==nil)
        testing.expect(t,e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::other"))!=nil)
        rows:=a.cleanup_review.overview.allocations
        testing.expect(t,len(rows)==1 && rows[0].fate==.Unreleased)
    }

    @test
    index_handoff_rejects_edit_after_cache_publication :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,path:=handoff_fixture(t); defer switch_test_close(a)
        thread.join(a.index_job.worker)
        testing.expect(t,os.exists(e.index_cache_path(a.root)))
        handoff_edit(t,path)
        service_index_job(a)
        testing.expect(t,a.catalog==nil,"Never expose a known-stale preview, even for a single frame")
        expect_handoff_edit(t,a)
        refresh_index(a); expect_handoff_edit(t,a)
        testing.expect(t,a.cleanup_review.cache_hit)
    }

    @test
    memory_handoff_rejects_completed_cache_hit_and_miss :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for hit in ([]bool{false,true}) {
            a,path:=handoff_fixture(t); defer switch_test_close(a)
            index_cache_test_service(t,a)
            v:=&a.cleanup_review
            if hit { await_reindexed_memory(t,a); dismiss_cleanup_review(v) }
            prepare_cleanup_review(a)
            if !testing.expect(t,v.pending!=nil) { return }
            thread.join(v.pending.worker)
            testing.expect(t,!v.pending.stale && v.pending.cache_hit==hit && os.exists(e.memory_cache_path(a.root,false)))
            handoff_edit(t,path)
            prepare_cleanup_review(a)
            testing.expect(t,!v.ready)
            expect_handoff_edit(t,a)
        }
    }

    @test
    index_handoff_rechecks_deferred_syntax_and_directory_membership :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        first,path:=handoff_fixture(t)
        index_cache_test_service(t,first)
        root,home:=strings.clone(first.root),strings.clone(first.local_root)
        switch_test_close(first)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        thread.join(a.index_job.worker)
        a.view_mode=.Source
        service_index_job(a)
        if !testing.expect(t,a.catalog!=nil && a.catalog.syntax_pending) { return }
        _=request_project_syntax(a)
        thread.join(a.index_job.worker)
        extra:=e.join_path(a.root,"extra.odin")
        testing.expect(t,os.write_entire_file(extra,"package demo\nadded :: 1\n")==nil)
        service_index_job(a)
        testing.expect(t,a.catalog==nil || a.catalog.syntax_pending)
        await_reindexed_memory(t,a)
        testing.expect(t,a.catalog.file_count==2 && e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::added"))!=nil)
        refresh_index(a); thread.join(a.index_job.worker)
        renamed:=e.join_path(a.root,"renamed.odin")
        testing.expect(t,os.rename(path,renamed)==nil && os.remove(extra)==nil)
        service_index_job(a); testing.expect(t,a.catalog==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,a.catalog.file_count==1 && e.same_path(a.catalog.sources[0].path,renamed))
    }

    @test
    index_handoff_edit_while_writing_cache :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:^Editor
        defer if a!=nil { switch_test_close(a) }
        {
            // The cache writer takes this lock after preview publication.
            // Hold it only through the edit, never while joining a worker.
            sync.mutex_lock(&e.index_writer_mutex); defer sync.mutex_unlock(&e.index_writer_mutex)
            path:string
            a,path=handoff_fixture(t)
            for !e.job_preview_ready(a.index_job) { thread.yield() }
            if !testing.expect(t,!e.job_done(a.index_job)) { return }
            service_index_job(a)
            handoff_edit(t,path)
        }
        thread.join(a.index_job.worker)
        testing.expect(t,os.exists(e.index_cache_path(a.root)))
        service_index_job(a)
        testing.expect(t,a.scan_job!=nil || a.catalog==nil)
        expect_handoff_edit(t,a)
        refresh_index(a)
        expect_handoff_edit(t,a)
        testing.expect(t,a.cleanup_review.cache_hit)
    }

    @test
    index_handoff_checks_live_preview_before_worker_exit :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,path:=handoff_fixture(t); defer switch_test_close(a)
        e.destroy_job(a.index_job)
        retired:=false
        a.index_job=switch_test_job(a,.Index,&retired)
        for !e.job_preview_ready(a.index_job) { thread.yield() }
        testing.expect(t,!e.job_done(a.index_job))
        handoff_edit(t,path)
        service_index_job(a)
        testing.expect(t,a.catalog==nil)
        expect_handoff_edit(t,a)
        testing.expect(t,retired)
    }

    @test
    index_handoff_rechecks_focus_scan_and_unwatched_sources :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,path:=handoff_fixture(t); defer switch_test_close(a)
        thread.join(a.index_job.worker)
        // Exercise the async fallback even when native notifications work.
        e.destroy_source_guard(&a.index_job.source_guard)
        a.index_job.source_guard.incomplete=true
        service_index_job(a)
        if !testing.expect(t,a.catalog==nil && a.scan_job!=nil) { return }
        await_reindexed_memory(t,a)
        testing.expect(t,a.cleanup_review.ready)
        refresh_index(a); await_reindexed_memory(t,a)
        service_source_scan(a,false); service_source_scan(a,true)
        if !testing.expect(t,a.scan_job!=nil) { return }
        thread.join(a.scan_job.worker)
        testing.expect(t,a.scan_job.changed_sources==0)
        handoff_edit(t,path)
        service_source_scan(a,true)
        if !testing.expect(t,a.scan_job!=nil) { return }
        thread.join(a.scan_job.worker)
        service_source_scan(a,true)
        testing.expect(t,!a.cleanup_review.ready && a.catalog==nil)
        expect_handoff_edit(t,a)
    }

    @test
    external_scope_retires_ready_analysis :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,_:=handoff_fixture(t); defer switch_test_close(a)
        await_reindexed_memory(t,a)
        testing.expect(t,len(a.cleanup_review.overview.allocations)==1)
        testing.expect_value(t,e.write_metadata_file(analysis_scope_path(a.root),transmute([]u8)string(`{"paths":["main.odin"]}`)),"")
        service_source_scan(a,false); service_source_scan(a,true)
        testing.expect(t,!a.cleanup_review.ready && a.catalog==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,a.catalog.file_count==0 && len(a.cleanup_review.overview.allocations)==0)
    }

    @test
    index_handoff_settings_and_external_scope_invalidate_memory :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,_:=handoff_fixture(t); defer switch_test_close(a)
        thread.join(a.index_job.worker)
        append(&a.project.config.defines,"AFTER=true")
        service_index_job(a); testing.expect(t,a.catalog==nil)
        index_cache_test_service(t,a)
        testing.expect(t,a.catalog.build_defines[0]=="AFTER=true")
        prepare_cleanup_review(a); thread.join(a.cleanup_review.pending.worker)
        a.project.config.target="linux_amd64"; a.project.config.compiler="changed-compiler"
        prepare_cleanup_review(a)
        testing.expect(t,!a.cleanup_review.ready && a.catalog==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,a.catalog.build_target=="linux_amd64" && a.catalog.analysis_settings.compiler=="changed-compiler")
        scope:=analysis_scope_path(a.root)
        testing.expect_value(t,e.write_metadata_file(scope,transmute([]u8)string(`{"paths":["main.odin"]}`)),"")
        when ODIN_OS==.Windows || ODIN_OS==.Linux { service_index_job(a) }
        else { service_source_scan(a,true) }
        testing.expect(t,!a.cleanup_review.ready && a.catalog==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,a.catalog.file_count==0 && len(a.cleanup_review.overview.allocations)==0)
        testing.expect(t,os.remove(scope)==nil)
        service_source_scan(a,false); service_source_scan(a,true)
        await_reindexed_memory(t,a)
        testing.expect(t,a.catalog.file_count==1 && len(a.cleanup_review.overview.allocations)==1)
    }
}
