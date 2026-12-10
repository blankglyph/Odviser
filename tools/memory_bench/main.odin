package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import e "../../src/engine"

// One invocation per sample. Only the disposable workspace receives cache writes.
main :: proc() {
    when e.MEMORY_BENCH {
        if len(os.args)==4 {
            width,ok:=strconv.parse_int(os.args[3])
            if !ok || width<1 { os.exit(2) }
            e.bench_workers=width
        } else if len(os.args)!=3 { fmt.eprintln("Expected source and isolated workspace"); os.exit(2) }
        e.bench_start()
        arena: mem.Dynamic_Arena
        backing:e.Bench_Backing
        blocks:=e.bench_backing(&backing)
        defer e.bench_release(&backing)
        mem.dynamic_arena_init(&arena,blocks,blocks)
        defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=e.absolute_path(os.args[1])
        work:=e.absolute_path(os.args[2])
        if e.same_path(root,work) || e.path_is_within(root,work) { os.exit(2) }
        c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT},cache_path=e.index_cache_path(work))
        first:=e.bench_now()
        key:=e.memory_cache_key(&c,false)
        path:=e.memory_cache_path(work,false)
        idx:e.Cleanup_Index
        overview:e.Memory_Overview
        inc:e.Memory_Increment
        defer e.memory_finish_increment(&inc)
        hit:=e.load_memory_cache(path,key,&idx,&overview)
        if !hit { hit=e.memory_prepare_increment(&inc,&c,false,path,key,&idx,&overview) }
        if !hit {
            idx=e.build_cleanup_index(&c,increment=&inc)
            e.bench_storage.rss_after_index=e.bench_resident()
            overview=e.memory_overview(&idx,&c)
            e.bench_storage.rss_after_overview=e.bench_resident()
        }
        if e.count_changed_sources(c.root,&c.analysis_settings,c.sources[:],verify_content=true,
                                   imported_directories=c.imported_directories[:])!=0 {
            fmt.eprintln("Sources changed during analysis"); os.exit(3)
        }
        ready:=e.bench_now()
        if !hit { _=e.save_memory_cache(path,key,&idx,&overview) }
        e.bench_storage.root=e.bench_region(&backing)
        e.bench_emit(&c,&idx,&overview,hit,first,ready,&arena)
    } else {
        fmt.eprintln("Build with -define:ODVISER_MEMORY_BENCH=true"); os.exit(2)
    }
}
