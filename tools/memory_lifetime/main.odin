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
Task :: struct {
    catalog:^e.Catalog,
    arena:^mem.Dynamic_Arena,
    progress:e.Memory_Progress,
    target:e.Memory_Stage,
    stop,interrupted:bool,
}
cancel_worker :: proc(t:^thread.Thread) {
    job:=(^Task)(t.data)
    context.allocator=mem.dynamic_arena_allocator(job.arena)
    idx:=e.build_cleanup_index(job.catalog,stop=&job.stop,progress=&job.progress)
    if job.target!=.Procedures {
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
        key:=e.memory_cache_key(&c,false)
        for phase in ([]string{"fresh","refresh","cancel","cancel_search","cancel_hazards","cache"}) {
            backing:e.Bench_Backing
            blocks:=e.bench_backing(&backing)
            arena:mem.Dynamic_Arena
            mem.dynamic_arena_init(&arena,blocks,blocks)
            start:=e.bench_resident()
            if phase=="cancel" || phase=="cancel_search" || phase=="cancel_hazards" {
                job:=Task{catalog=&c,arena=&arena,target=.Procedures}
                if phase=="cancel_search" { job.target=.Allocators }
                if phase=="cancel_hazards" { job.target=.Hazards }
                worker:=thread.create(cancel_worker)
                worker.data=&job; thread.start(worker)
                for !thread.is_done(worker) {
                    sample:=e.memory_progress_snapshot(&job.progress)
                    if sample.stage>=job.target && (sample.stage!=.Allocators || sample.completed>0) {
                        sync.atomic_store(&job.stop,true)
                        break
                    }
                    if sample.stage>=.Preparing_Analysis { thread.yield() }
                    else { time.sleep(time.Millisecond) }
                }
                thread.join(worker); thread.destroy(worker)
                assert(job.stop && (job.target==.Procedures || job.interrupted))
            } else {
                context.allocator=mem.dynamic_arena_allocator(&arena)
                idx:e.Cleanup_Index
                overview:e.Memory_Overview
                lookup:e.Memory_Evidence_Index
                if phase=="cache" {
                    assert(e.load_memory_cache(path,key,&idx,&overview))
                    lookup=e.memory_evidence_index(&idx,&overview)
                } else {
                    idx=e.build_cleanup_index(&c)
                    overview=e.memory_overview(&idx,&c,prepared=&lookup)
                    if phase=="fresh" { assert(e.save_memory_cache(path,key,&idx,&overview)) }
                }
                assert(!overview.interrupted && len(idx.allocations)==len(overview.allocations))
            }
            live:=e.bench_region(&backing).live
            ready:=e.bench_resident()
            mem.dynamic_arena_destroy(&arena)
            e.bench_release(&backing)
            fmt.println(cycle,phase,start,ready,live,e.bench_resident())
        }
    }
}
main :: proc() {
    when e.MEMORY_BENCH {
        assert(len(os.args)==5)
        e.bench_start()
        defer { delete(e.bench_storage.worker_outputs) }
        for cycle in 0..<4 {
            project(os.args[1+2*(cycle%2)],os.args[2+2*(cycle%2)],cycle)
            free_all(context.temp_allocator)
            fmt.println(cycle,"retired",0,0,0,e.bench_resident())
        }
    } else { panic("Requires -define:ODVISER_MEMORY_BENCH=true") }
}
