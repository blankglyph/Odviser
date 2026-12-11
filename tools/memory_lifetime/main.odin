package main

import e "../../src/engine"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"

// One process, alternating disposable projects. Rebuild with the same catalog,
// retire the arena on refresh, cancel during indexing, then reopen the cache.
RESIDENT :: #config(ODVISER_MEMORY_ROWS,false)
Task :: struct {
    old,out:^e.Memory_Row_Image,
    catalog:^e.Catalog,
    miss_path:string,
    key:u64,
    arena:^mem.Dynamic_Arena,
    progress:e.Memory_Progress,
    target:e.Memory_Stage,
    stop,interrupted:bool,
}
// Force a real refresh with the pinned graph available. The deliberately
// absent manifest keeps the disk hit from bypassing the lifecycle under test.
prepare_refresh :: proc(inc:^e.Memory_Increment,c:^e.Catalog,path:string,key:u64)->^e.Memory_Increment {
    when e.MEMORY_CONNECTED {
        idx:e.Cleanup_Index
        overview:e.Memory_Overview
        assert(!e.memory_prepare_increment(inc,c,false,path,key,&idx,&overview) && inc.active)
        return inc
    } else { return nil }
}
cancel_worker :: proc(t:^thread.Thread) {
    job:=(^Task)(t.data)
    context.allocator=mem.dynamic_arena_allocator(job.arena)
    inc:e.Memory_Increment
    defer e.memory_finish_increment(&inc)
    increment:=prepare_refresh(&inc,job.catalog,job.miss_path,job.key)
    idx:=e.build_cleanup_index(job.catalog,stop=&job.stop,progress=&job.progress,previous_rows=job.old,rows=job.out,increment=increment)
    if job.target!=.Procedures && job.target!=.Linking {
        overview:=e.memory_overview(&idx,job.catalog,progress=&job.progress)
        job.interrupted=overview.interrupted && overview.limited
    }
}
when e.MEMORY_BENCH {
    project :: proc(root,work:string,cycle:int) {
        catalog_arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&catalog_arena)
        defer mem.dynamic_arena_destroy(&catalog_arena)
        context.allocator=mem.dynamic_arena_allocator(&catalog_arena)
        c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
        assert(len(c.entries)>0)
        path:=e.memory_cache_path(work,false)
        miss_path:=e.join_path(work,"refresh-probe.bin")
        key:=e.memory_cache_key(&c,false)
        published:e.Memory_Row_Image
        defer e.memory_rows_destroy(&published)
        for phase in ([]string{"fresh","refresh","cancel","cancel_link","cancel_search","cancel_hazards","cache"}) {
            if phase=="cancel_link" && !RESIDENT { continue }
            candidate:e.Memory_Row_Image
            old,out:^e.Memory_Row_Image
            when RESIDENT { old=&published; out=&candidate }
            backing:e.Bench_Backing
            blocks:=e.bench_backing(&backing)
            arena:mem.Dynamic_Arena
            mem.dynamic_arena_init(&arena,blocks,blocks)
            start:=e.bench_resident()
            begin:=e.bench_now()
            if phase=="cancel" || phase=="cancel_link" || phase=="cancel_search" || phase=="cancel_hazards" {
                job:=Task{catalog=&c,arena=&arena,target=.Procedures,old=old,out=out,miss_path=miss_path,key=key}
                if phase=="cancel_link" { job.target=.Linking }
                if phase=="cancel_search" { job.target=.Allocators }
                if phase=="cancel_hazards" { job.target=.Hazards }
                // A small project can finish linking inside a single sleep.
                // Retry a missed window with fresh private storage. A finished
                // candidate never counts as a canceled linker.
                for attempt in 0..<4 {
                    worker:=thread.create(cancel_worker)
                    worker.data=&job; thread.start(worker)
                    for !thread.is_done(worker) {
                        sample:=e.memory_progress_snapshot(&job.progress)
                        if sample.stage>=job.target && (sample.stage!=.Allocators || sample.completed>0) {
                            sync.atomic_store(&job.stop,true)
                            break
                        }
                        if job.target==.Linking || sample.stage>=.Preparing_Analysis { thread.yield() }
                        else { time.sleep(time.Millisecond) }
                    }
                    thread.join(worker); thread.destroy(worker)
                    if job.target!=.Linking || job.stop && !candidate.frozen { break }
                    assert(attempt<3)
                    e.memory_rows_destroy(&candidate)
                    mem.dynamic_arena_free_all(&arena)
                    job.stop=false; job.progress={}
                }
                assert(job.stop && (job.target==.Procedures || job.target==.Linking || job.interrupted))
            } else {
                context.allocator=mem.dynamic_arena_allocator(&arena)
                idx:e.Cleanup_Index
                overview:e.Memory_Overview
                lookup:e.Memory_Evidence_Index
                if phase=="cache" {
                    e.memory_rows_destroy(&published)
                    assert(e.load_memory_cache(path,key,&idx,&overview))
                    lookup=e.memory_evidence_index(&idx,&overview)
                } else {
                    inc:e.Memory_Increment
                    defer e.memory_finish_increment(&inc)
                    increment:=prepare_refresh(&inc,&c,miss_path,key)
                    idx=e.build_cleanup_index(&c,previous_rows=old,rows=out,increment=increment)
                    when e.MEMORY_CONNECTED {
                        if phase=="refresh" { assert(inc.group_hits>0 && candidate.connected!=nil) }
                    }
                    when RESIDENT {
                        assert(candidate.frozen)
                        if phase=="refresh" { assert(candidate.shared_links>0) }
                        e.memory_rows_destroy(&published)
                        published=candidate; candidate={}
                    }
                    overview=e.memory_overview(&idx,&c,prepared=&lookup)
                    if phase=="fresh" { assert(e.save_memory_cache(path,key,&idx,&overview)) }
                }
                assert(!overview.interrupted && len(idx.allocations)==len(overview.allocations))
            }
            when RESIDENT {
                e.memory_rows_destroy(&candidate)
                for block in published.blocks { assert(block.refs==1) }
                if published.connected!=nil { assert(published.connected.refs==1) }
            }
            live:=e.bench_region(&backing).live
            ready:=e.bench_resident()
            mem.dynamic_arena_destroy(&arena)
            e.bench_release(&backing)
            fmt.println(cycle,phase,start,ready,live,e.bench_resident(),e.bench_now()-begin,published.obsolete_bytes)
        }
    }
}
main :: proc() {
    when e.MEMORY_BENCH {
        assert(len(os.args)==5)
        e.bench_start()
        defer { delete(e.bench_storage.worker_outputs) }
        for cycle in 0..<4 {
            begin:=e.bench_now()
            project(os.args[1+2*(cycle%2)],os.args[2+2*(cycle%2)],cycle)
            free_all(context.temp_allocator)
            fmt.println(cycle,"retired",0,0,0,e.bench_resident(),e.bench_now()-begin,0)
        }
    } else { panic("Requires -define:ODVISER_MEMORY_BENCH=true") }
}
