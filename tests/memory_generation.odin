package acceptance

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../src/engine"

// Pin a reader across many replacements. Alternate small edits, large
// deletions, configuration changes, abandoned builds and rejected results.
// Each epoch retires its builder before the next reader touches the image.
@test
memory_generation_retirement :: proc(t:^testing.T) {
    when e.MEMORY_BENCH { e.bench_start() }
    start:=e.bench_now()
    pinned,current:e.Memory_Row_Image
    defer e.memory_rows_destroy(&pinned)
    defer e.memory_rows_destroy(&current)
    max_live,max_dead,max_blocks,discarded:=0,0,0,0
    retire,total,max_retire:i64
    for epoch in 0..<1000 {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        candidate:e.Memory_Row_Image
        stop:=false
        idx:=e.Cleanup_Index{stop=&stop}
        e.memory_rows_begin(&idx,&current,&candidate,u64(epoch/53),context.allocator)
        // Cross a scratch region boundary and leave completely empty pages.
        count:=9300 if epoch%31==2 else 128 if epoch%31==3 else 512
        idx.next=count+2
        for i in 1..=count {
            if i==epoch%127+1 { continue }
            e.cleanup_link(&idx,i,i+1,call=i,evidence=i)
        }
        stop=epoch%19==5
        e.memory_rows_freeze(&idx)
        testing.expect_value(t,candidate.frozen,!stop)
        for pool in candidate.pending { testing.expect_value(t,cap(pool.pages),0) }
        reject:=stop || epoch%17==7
        if !reject {
            testing.expect(t,candidate.obsolete_bytes<=candidate.live_bytes)
            // Compute live and physical bytes without any cached occupancy.
            physical:=0
            seen:=make(map[^e.Memory_Row_Block]bool)
            for block in candidate.blocks {
                testing.expect(t,!(block in seen))
                seen[block]=true
                physical+=len(block.arcs)*size_of(e.Cleanup_Arc)+len(block.details)*size_of(e.Cleanup_Arc_Detail)
            }
            testing.expect_value(t,physical,candidate.live_bytes+candidate.obsolete_bytes)
            testing.expect_value(t,candidate.live_bytes,2*(count-1)*(size_of(e.Cleanup_Arc)+size_of(e.Cleanup_Arc_Detail)))
            max_live=max(max_live,candidate.live_bytes)
            max_dead=max(max_dead,candidate.obsolete_bytes)
            max_blocks=max(max_blocks,len(candidate.blocks))
            for i in 1..=count {
                f:=e.cleanup_edges(idx.forward,i)
                r:=e.cleanup_edges(idx.backward,i+1)
                if i==epoch%127+1 {
                    testing.expect(t,len(f.arcs)==0 && len(r.arcs)==0)
                } else if len(f.arcs)!=1 || len(r.arcs)!=1 ||
                          e.cleanup_at(f,0)!=(e.Cleanup_Edge{to=i+1,call=i,evidence=i}) ||
                          e.cleanup_at(r,0)!=(e.Cleanup_Edge{to=i,call= -i,evidence=i}) {
                    testing.expect(t,false,"wrong forward or reverse relationship")
                    break
                }
            }
        }
        retire=e.bench_now()
        if reject {
            discarded+=1
            e.memory_rows_destroy(&candidate)
        } else {
            if epoch%41==1 {
                e.memory_rows_destroy(&pinned)
                pinned=current
            } else { e.memory_rows_destroy(&current) }
            current=candidate
        }
        elapsed:=e.bench_now()-retire
        total+=elapsed; max_retire=max(max_retire,elapsed)
        refs:=make(map[^e.Memory_Row_Block]int)
        for block in pinned.blocks { refs[block]+=1 }
        for block in current.blocks { refs[block]+=1 }
        for block,n in refs { testing.expect_value(t,block.refs,n) }
        if pinned.frozen {
            row:=e.memory_image_row(&pinned,0,128)
            testing.expect(t,len(row.arcs)==1 && e.cleanup_expand(row.arcs[0]).evidence==128)
        }
        when e.MEMORY_BENCH {
            if epoch%100==99 { fmt.println("RSS",epoch+1,e.bench_resident()) }
        }
    }
    when e.MEMORY_BENCH {
        fmt.println("RETIREMENT",discarded,max_live,max_dead,max_blocks,total,max_retire,e.bench_now()-start)
    }
}

// Signal cancellation at the first owner-page allocation, after adoption
// has pinned the old slabs. Forward packing finishes the replacement page
// before the reverse-directory check observes the stop.
@test
memory_generation_partial_freeze :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    previous,next:e.Memory_Row_Image
    defer e.memory_rows_destroy(&previous)
    _=row_fixture(nil,&previous,2,1,false)
    Hook :: struct { allocator:mem.Allocator, stopped:bool }
    observe :: proc(data:rawptr,mode:mem.Allocator_Mode,size,alignment:int,old:rawptr,old_size:int,
                    loc:=#caller_location)->([]byte,mem.Allocator_Error) {
        hook:=cast(^Hook)data
        if size==size_of(e.Memory_Row_Page) { hook.stopped=true }
        a:=hook.allocator
        return a.procedure(a.data,mode,size,alignment,old,old_size,loc)
    }
    hook:Hook
    idx:=e.Cleanup_Index{stop=&hook.stopped}
    e.memory_rows_begin(&idx,&previous,&next,123,context.allocator)
    idx.next=40
    for v in 1..<25 { e.cleanup_link(&idx,v,v+1,call=v,path=2,evidence=v) }
    e.cleanup_link(&idx,26,27)
    hook.allocator=next.arena.out_band_allocations.allocator
    next.arena.out_band_allocations.allocator={observe,&hook}
    next.arena.out_band_size=1
    e.memory_rows_freeze(&idx)
    testing.expect(t,hook.stopped && !next.frozen && len(next.blocks)==3)
    testing.expect(t,len(idx.forward.pages)==0 && len(idx.backward.pages)==0)
    for block in previous.blocks { testing.expect_value(t,block.refs,2) }
    e.memory_rows_destroy(&next)
    for block in previous.blocks { testing.expect_value(t,block.refs,1) }
    testing.expect_value(t,len(e.memory_image_row(&previous,0,30).arcs),2)
}

@test
memory_generation_batch_reuse :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    image:e.Memory_Row_Image
    defer e.memory_rows_destroy(&image)
    for epoch in 0..<2 {
        next:e.Memory_Row_Image
        idx:e.Cleanup_Index
        e.memory_rows_begin(&idx,&image,&next,1,context.allocator)
        idx.next=5
        idx.batch=new(e.Cleanup_Edge_Batch)
        tracker:mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracker,context.allocator,context.allocator)
        defer mem.tracking_allocator_destroy(&tracker)
        idx.forward.allocator=mem.tracking_allocator(&tracker)
        // The matching batch only borrows arcs. No new detail should be
        // encoded for a transient link that both directions already own.
        for i in 1..=e.CLEANUP_EDGE_BATCH_SIZE {
            e.cleanup_link(&idx,1,2,call=3,evidence=i)
        }
        if epoch==1 { testing.expect_value(t,tracker.total_allocation_count,0) }
        // A partially filled tail is invisible until the flush. Replacing
        // its destination must remove the final support of the old reverse.
        e.cleanup_link(&idx,1,4+epoch,call=3,evidence=7)
        testing.expect_value(t,len(e.cleanup_edges(idx.backward,4+epoch).arcs),0)
        e.cleanup_flush_edges(&idx)
        e.memory_rows_freeze(&idx)
        e.memory_rows_destroy(&image)
        image=next
        forward:=e.memory_image_row(&image,0,1)
        testing.expect_value(t,len(forward.arcs),e.CLEANUP_EDGE_BATCH_SIZE+1)
        for arc,i in forward.arcs[:e.CLEANUP_EDGE_BATCH_SIZE] {
            testing.expect_value(t,e.cleanup_expand(arc),e.Cleanup_Edge{to=2,call=3,evidence=i+1})
        }
        testing.expect_value(t,e.cleanup_expand(forward.arcs[e.CLEANUP_EDGE_BATCH_SIZE]),e.Cleanup_Edge{to=4+epoch,call=3,evidence=7})
        back:=e.memory_image_row(&image,1,4+epoch)
        testing.expect_value(t,len(back.arcs),1)
        testing.expect_value(t,e.cleanup_expand(back.arcs[0]),e.Cleanup_Edge{to=1,call= -3,evidence=7})
        testing.expect_value(t,len(e.memory_image_row(&image,1,5-epoch).arcs),0)
    }
}

@test
memory_generation_wide_rows :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    image:e.Memory_Row_Image
    defer e.memory_rows_destroy(&image)
    for epoch in 0..<2 {
        next:e.Memory_Row_Image
        idx:e.Cleanup_Index
        e.memory_rows_begin(&idx,&image,&next,1,context.allocator)
        idx.next=2
        idx.batch=new(e.Cleanup_Edge_Batch)
        n:=int(max(u16))+2
        for i in 1..=n { e.cleanup_link(&idx,1,2,evidence=i) }
        e.cleanup_flush_edges(&idx)
        e.memory_rows_freeze(&idx)
        e.memory_rows_destroy(&image)
        image=next
        row:=e.memory_image_row(&image,0,1)
        testing.expect_value(t,row.bytes,n*(size_of(e.Cleanup_Arc)+size_of(e.Cleanup_Arc_Detail)))
        testing.expect_value(t,e.cleanup_expand(row.arcs[n-1]).evidence,n)
        if epoch>0 { testing.expect_value(t,image.shared_links,n) }
    }
    when size_of(int)>4 {
        old:=e.Memory_Row_Image{values=int(max(u32))+1}
        b:=e.Memory_Row_Build{old=&old,scratch=context.allocator}
        b.wide.allocator=context.allocator
        e.memory_prior_append(&b,old.values)
        testing.expect_value(t,e.memory_prior(&b,0),old.values)
    }
}

@test
memory_generation_chunk_boundaries :: proc(t:^testing.T) {
    // Exercise the last element and exact lengths on both allocation paths.
    // Keep each block alive until after writes to the next one.
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    image:e.Memory_Row_Image
    defer e.memory_rows_destroy(&image)
    idx:e.Cleanup_Index
    e.memory_rows_begin(&idx,nil,&image,1,context.allocator)
    sizes:=[5]int{1023,1024,1025,4097,32769}
    rows:[len(sizes)][]e.Cleanup_Arc
    for n,i in sizes {
        rows[i]=e.memory_row_buffer(idx.row_build,0,i*8192+1,n,context.allocator)
        testing.expect_value(t,len(rows[i]),n)
        rows[i][0].endpoint=i+1
        rows[i][n-1].endpoint=n
        testing.expect_value(t,len(image.pending[0].pages[i].arcs),n)
    }
    for n,i in sizes {
        testing.expect_value(t,rows[i][0].endpoint,i+1)
        testing.expect_value(t,rows[i][n-1].endpoint,n)
    }
    e.memory_rows_discard_pending(&image)
    testing.expect_value(t,cap(image.pending[0].pages),0)
}
