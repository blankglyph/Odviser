package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import e "../engine"

when ODIN_TEST {
    @test
    background_memory_cold_and_cached_opens_match_on_demand :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        local:=memory_cache_test_workspace(t)
        source:=e.join_path(local,"source")
        copy_test_project("tests/fixtures/memory_call_fates",source)
        expected:string
        for pass in 0..<3 {
            a:=path_test_editor(source,ready=false)
            mem.dynamic_arena_init(&a.session_arena)
            defer {
                path_test_close(a); e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store)
                mem.dynamic_arena_destroy(&a.session_arena); delete(a.status_owned,runtime.heap_allocator())
            }
            a.view_mode=.Source; a.tabs.items[0].map_kind=.None
            a.local_root=local; a.settings_root=e.join_path(local,"settings"); a.explore_only=true
            a.project=e.new_project(); a.project.config.odin_root=ODIN_ROOT
            a.memory_preload_disabled=load_memory_preload_disabled(a.settings_root)
            testing.expect_value(t,a.memory_preload_disabled,pass==1)
            v:=&a.cleanup_review
            refresh_index(a)
            for _ in 0..<5000 {
                service_index_job(a); service_memory_preload(a)
                if (v.ready || pass==1 && a.catalog!=nil) && e.job_done(a.index_job) { break }
                time.sleep(time.Millisecond)
            }
            testing.expect(t,!cleanup_tab_active(a) && len(a.tabs.items)==1)
            if !testing.expect(t,e.job_done(a.index_job)) { return }
            if !testing.expectf(t,a.index_job.cache_error=="" && os.exists(e.index_cache_path(source)),
                                "Pass %d: index save failed: %s",pass,a.index_job.cache_error) { return }
            if pass==1 {
                if !testing.expect(t,a.catalog!=nil && a.catalog.syntax_pending && !a.index_job.full_syntax_requested && v.pending==nil && !v.ready) { return }
                // Keep the cached catalog but force an independent, on-demand analysis.
                testing.expect(t,os.remove(e.memory_cache_path(source,false))==nil)
            } else if !testing.expect(t,v.ready && v.map_model.total>0 && v.cache_hit==(pass==2)) { return }
            generation:=v.generation
            a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
            await_reindexed_memory(t,a)
            if !testing.expect(t,cleanup_tab_active(a) && v.ready && v.cache_hit==(pass==2)) { return }
            if pass!=1 { testing.expect_value(t,v.generation,generation) }
            rows:=memory_cache_test_rows(t,v)
            if pass==0 {
                if !testing.expect(t,len(v.overview.warnings)>0 && len(v.overview.allocations)>0) { return }
                expected=rows
            } else { testing.expect_value(t,rows,expected) }
            close_editor_tab(a,a.tabs.active)
            testing.expect_value(t,v.ready,pass!=1)
            if pass<2 {
                main_menu_run(a,.Settings)
                path_test_click(t,a,proc(a:^Editor) { popup_ui(a,1440,920) },"Load Memory overview when a project opens",true)
                testing.expect_value(t,load_memory_preload_disabled(a.settings_root),pass==0)
            }
        }
    }

    @test
    background_memory_shares_and_cancels_the_running_worker :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=path_test_editor("tests/fixtures/memory_selectors",ready=false); defer path_test_close(a)
        a.tabs.items[0].map_kind=.None
        service_memory_preload(a); v:=&a.cleanup_review; job:=v.pending
        if !testing.expect(t,job!=nil) { return }
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        close_editor_tab(a,a.tabs.active)
        testing.expect(t,v.pending==job && !sync.atomic_load(&job.stop))
        set_memory_preload(a,false)
        testing.expect(t,v.pending==job && sync.atomic_load(&job.stop))
        for _ in 0..<5000 {
            service_memory_preload(a)
            if v.pending==nil { break }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,v.pending==nil && !v.ready)
        set_memory_preload(a,true); service_memory_preload(a)
        if !testing.expect(t,v.pending!=nil) { return }
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        set_memory_preload(a,false)
        testing.expect(t,!sync.atomic_load(&v.pending.stop))
        await_memory_review(a)
        testing.expect(t,v.ready && len(v.overview.allocations)==1)
    }

    @test
    first_visit_shares_only_a_future_preload_check :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for after_check in ([]bool{false,true}) {
            a,path:=handoff_fixture(t); defer switch_test_close(a)
            index_cache_test_service(t,a)
            v:=&a.cleanup_review
            heap:=runtime.heap_allocator()
            mem.dynamic_arena_init(&v.index_arena,heap,heap)
            job:=new(Cleanup_Review_Build,heap)
            job.catalog=a.catalog; job.arena=&v.index_arena; job.verify_sources=true
            v.pending=job; v.check_on_use=true
            // Hold the real worker on either side of verification. In both
            // cases it is still running when the user asks to open Memory.
            Gate :: struct { barrier:sync.Barrier, job:^Cleanup_Review_Build, after:bool }
            gate:=Gate{job=job,after=after_check}; sync.barrier_init(&gate.barrier,2)
            job.worker=thread.create(proc(worker:^thread.Thread) {
                g:=(^Gate)(worker.data); worker.data=g.job
                if g.after { cleanup_review_worker(worker) }
                sync.barrier_wait(&g.barrier)
                sync.barrier_wait(&g.barrier)
                if !g.after { cleanup_review_worker(worker) }
            })
            job.worker.data=&gate; thread.start(job.worker)
            sync.barrier_wait(&gate.barrier)
            prepare_cleanup_review(a)
            testing.expect_value(t,v.check_on_use,after_check)
            sync.barrier_wait(&gate.barrier)
            thread.join(job.worker)
            testing.expect(t,!job.stale && job.verification_started)
            if after_check { handoff_edit(t,path) }
            service_memory_preload(a)
            if after_check {
                prepare_cleanup_review(a)
                testing.expect(t,!v.ready)
                expect_handoff_edit(t,a)
            } else {
                await_reindexed_memory(t,a)
                testing.expect(t,!v.check_on_use && v.ready && v.pending==nil)
                testing.expect(t,v.overview.allocations[0].fate==.Released)
            }
        }
    }

    @test
    first_visit_rechecks_sources_edited_after_preloading :: proc(t:^testing.T) {
        check_edited_preload(t,installed=true)
    }

    @test
    first_visit_rechecks_completed_preload_before_installation :: proc(t:^testing.T) {
        check_edited_preload(t,installed=false)
        check_edited_preload(t,installed=false,protected=true)
    }

    check_edited_preload :: proc(t:^testing.T,installed:bool,protected:=false) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        local:=memory_cache_test_workspace(t); source:=e.join_path(local,"source")
        path:=e.join_path(source,"main.odin")
        if !testing.expect(t,os.make_directory_all(source)==nil) { return }
        before :: "package fixture\nrun :: proc() { p:=new(int); free(p) }"
        after  :: "package fixture\nrun :: proc() { p:=new(int); _ = p   }"
        if !testing.expect(t,len(before)==len(after) && os.write_entire_file(path,before)==nil) { return }
        a:=path_test_editor(source,ready=false)
        mem.dynamic_arena_init(&a.session_arena)
        defer {
            path_test_close(a); e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store)
            mem.dynamic_arena_destroy(&a.session_arena); delete(a.status_owned,runtime.heap_allocator())
        }
        a.project=e.new_project(); a.view_mode=.Source; a.tabs.items[0].map_kind=.None
        a.local_root=local; a.protected_project=protected
        v:=&a.cleanup_review
        service_memory_preload(a)
        if !testing.expect(t,v.pending!=nil) { return }
        if installed {
            // A handoff can start another verification. Poll as the editor does,
            // without consuming the first visit's required content check.
            start:=time.tick_now()
            for !v.ready && time.tick_since(start)<5*time.Second {
                service_memory_preload(a)
                if !v.ready { time.sleep(time.Millisecond) }
            }
            if !testing.expect(t,v.ready,"Timed out waiting for Memory preload installation") { return }
            if !testing.expect(t,v.check_on_use && len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Released) { return }
        } else {
            thread.join(v.pending.worker)
            if !testing.expect(t,!v.ready && len(v.pending.overview.allocations)==1 && v.pending.overview.allocations[0].fate==.Released) { return }
        }
        stat,_:=os.stat(path,context.temp_allocator)
        if !testing.expect(t,os.write_entire_file(path,after)==nil && os.chtimes(path,stat.access_time,stat.modification_time)==nil) { return }
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        prepare_cleanup_review(a)
        if !testing.expect(t,!v.ready && v.pending!=nil && v.pending.verify_only==installed) { return }
        await_reindexed_memory(t,a)
        testing.expect(t,v.ready && !v.cache_hit && len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Unreleased)
    }
}
