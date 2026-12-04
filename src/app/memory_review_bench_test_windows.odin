#+build windows
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import e "../engine"
import "core:testing"
import "core:time"
import win "core:sys/windows"

when ODIN_TEST && #config(ODVISER_REVIEW_BENCH,false) {
    review_private_bytes :: proc()->int {
        info:win.PROCESS_MEMORY_COUNTERS_EX
        info.cb=size_of(info)
        if win.GetProcessMemoryInfo(win.GetCurrentProcess(),&info.counter,info.cb) { return int(info.PrivateUsage) }
        return -1
    }

    // Run alone with -o:speed -define:ODVISER_REVIEW_BENCH=true
    // -define:ODIN_TEST_NAMES=memory_review_save_benchmark
    @test
    memory_review_save_benchmark :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=report_test_open(TRACKING_FIXTURE,report_test_workspace(t)); defer report_test_close(a)
        i:=tracking_test_warning(a,"skipped")
        v:=&a.cleanup_review
        {
            scratch:mem.Dynamic_Arena
            heap:=runtime.heap_allocator()
            mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
            context.temp_allocator=mem.dynamic_arena_allocator(&scratch)
            reason:="Deliberately retained"
            // Same decision, alternating draft edits, then reopen/accept cycles.
            baseline,outband:int
            for mode in 0..<3 {
                start:=time.tick_now()
                for n in 1..=2000 {
                    intentional:=mode!=2 || n%2==0
                    if mode==1 {
                        if !testing.expect(t,begin_review_draft(a,i)) { return }
                        text_set(&a.review_draft.reason,reason if n%2==0 else "Another reason for keeping this allocation")
                    }
                    value:=text_get(&a.review_draft.reason) if mode==1 else reason
                    if !testing.expect(t,memory_save_disposition(a,i,value,intentional),a.status) { return }
                    mem.dynamic_arena_free_all(&scratch)
                    if n==1 || n==100 || n==200 || n==300 || n%1000==0 {
                        index:=&v.index_arena
                        if mode==0 && n==1 { baseline=review_occupied(index); outband=len(index.out_band_allocations) }
                        testing.expect(t,review_occupied(index)==baseline && len(index.out_band_allocations)==outband)
                        testing.expect(t,len(v.reviews.records)==int(intentional) && len(v.reviews.revisions)==1)
                        fmt.printf("mode=%d n=%d occupied=%d blocks=%d outband=%d records=%d revisions=%d private=%d elapsed=%v\n",
                            mode,n,review_occupied(index),len(index.used_blocks),len(index.out_band_allocations),
                            len(v.reviews.records),len(v.reviews.revisions),review_private_bytes(),time.tick_since(start))
                    }
                }
            }
            // Sample separately so per-allocation tracking does not distort timings.
            tracker:mem.Tracking_Allocator
            mem.tracking_allocator_init(&tracker,context.temp_allocator,heap)
            defer mem.tracking_allocator_destroy(&tracker)
            context.temp_allocator=mem.tracking_allocator(&tracker)
            testing.expect(t,memory_save_disposition(a,i,reason,true))
            fmt.printf("scratch allocations=%d bytes=%d\n",tracker.total_allocation_count,tracker.total_memory_allocated)
        }
    }

    // Keep both windows alive across conflicts, refreshes and A to B to A
    // switches. Sample after returning to the same findings each time.
    @test
    memory_review_lifecycle_benchmark :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"a"); other:=e.join_path(home,"b")
        copy_test_project(TRACKING_FIXTURE,root); copy_test_project(TRACKING_FIXTURE,other)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        b:=draft_test_open(t,home,root); defer switch_test_close(b)
        i:=draft_test_select(t,a,"skipped")
        if !testing.expect(t,memory_save_disposition(a,tracking_test_warning(a,"retained"),"Independent",true)) { return }
        dir,_:=memory_review_directory(a); lock:=e.join_path(dir,"reviews.lock")
        scratch:mem.Dynamic_Arena
        heap:=runtime.heap_allocator()
        mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
        start:=time.tick_now()
        baseline:int
        for n in 1..=64 {
            context.temp_allocator=mem.dynamic_arena_allocator(&scratch)
            defer mem.dynamic_arena_free_all(&scratch)
            j:=draft_test_select(t,b,"skipped")
            testing.expect(t,begin_review_draft(b,j))
            text_set(&b.review_draft.reason,"cancel"); discard_review_draft(b)
            testing.expect(t,begin_review_draft(b,j))
            reason:="odd" if n%2==1 else "even"
            text_set(&b.review_draft.reason,reason)
            if !testing.expect(t,reload_memory_review(a,i) && memory_save_disposition(a,i,"Other window",true)) { return }
            if !testing.expect(t,!memory_save_disposition(b,j,reason,true) && b.review_draft.conflict) { return }
            context.allocator=mem.dynamic_arena_allocator(&b.session_arena)
            refresh_index(b); await_reindexed_memory(t,b)
            j=draft_test_select(t,b,"skipped")
            if !testing.expect(t,b.review_draft.conflict && reload_memory_review(b,j) && text_get(&b.review_draft.reason)==reason) { return }
            if !testing.expect(t,os.remove(lock)==nil && os.make_directory_all(lock)==nil) { return }
            testing.expect(t,!memory_save_disposition(b,j,reason,true) && review_draft_pending(b))
            if !testing.expect(t,os.remove(lock)==nil && memory_save_disposition(b,j,reason,true)) { return }
            if !testing.expect(t,open_project_directory(b,other)) { return }
            await_reindexed_memory(t,b); memory_reviews_load(b)
            testing.expect(t,len(b.cleanup_review.reviews.records)==0)
            if !testing.expect(t,open_project_directory(b,root)) { return }
            await_reindexed_memory(t,b); memory_reviews_load(b)
            v:=&b.cleanup_review
            current,ok:=memory_disposition(b,tracking_test_warning(b,"skipped"))
            testing.expect(t,ok && current.reason==reason && len(v.reviews.records)==2)
            stable:=review_occupied(&a.cleanup_review.index_arena)
            if n==1 { baseline=stable }
            testing.expect_value(t,stable,baseline)
            if n==1 || n%8==0 {
                fmt.printf("cycle=%d unchanged_editor=%d reindexed_editor=%d records=%d private=%d elapsed=%v\n",
                    n,stable,review_occupied(&v.index_arena),len(v.reviews.records),review_private_bytes(),time.tick_since(start))
            }
        }
    }
}
