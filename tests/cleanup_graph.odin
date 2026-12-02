package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
cleanup_graph_preserves_parallel_edges_and_annotations_across_flushes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{forward={allocator=context.allocator},backward={allocator=context.allocator}}
    root:=1023; target:=2048
    e.cleanup_link(&idx,root,target,7)
    batch:e.Cleanup_Edge_Batch
    idx.batch=&batch
    e.cleanup_link(&idx,root,target,-7,12,.Contains_Key,19)
    e.cleanup_link(&idx,root,target,kind=.Backing,evidence=22)
    e.cleanup_flush_edges(&idx)
    e.cleanup_link(&idx,root,target,31,14,.Flow,23)
    e.cleanup_flush_edges(&idx)
    idx.batch=nil
    e.cleanup_link(&idx,root,target)
    expected:=[]e.Cleanup_Edge{{target,7,0,.Flow,0},{target,-7,12,.Contains_Key,19},
                                {target,0,0,.Backing,22},{target,31,14,.Flow,23},{target,0,0,.Flow,0}}
    outgoing:=e.cleanup_edges(idx.forward,root)
    incoming:=e.cleanup_edges(idx.backward,target)
    testing.expect_value(t,len(outgoing),len(expected))
    testing.expect_value(t,len(incoming),len(expected))
    for edge,i in expected {
        if i>=len(outgoing) || i>=len(incoming) { break }
        testing.expect_value(t,e.cleanup_expand(outgoing[i]),edge)
        reverse:=edge; reverse.to=root; reverse.call= -edge.call
        testing.expect_value(t,e.cleanup_expand(incoming[i]),reverse)
    }
    for missing in ([]int{-1,0,1024,2047,5000}) {
        testing.expect_value(t,len(e.cleanup_edges(idx.backward,missing)),0)
    }
}

@test
cleanup_search_reuses_storage_without_sharing_caller_results :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=7,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    // Actuals 1 and 2 enter the same formal and leave through separate calls.
    e.cleanup_link(&idx,1,3,10); e.cleanup_link(&idx,2,3,11)
    e.cleanup_link(&idx,3,4); e.cleanup_link(&idx,4,5,-10); e.cleanup_link(&idx,4,6,-11)
    e.cleanup_link(&idx,5,7,kind=.Contains_Key)
    observed:=make([]bool,8); observed[5]=true; observed[6]=true; observed[7]=true
    search:=e.Cleanup_Search{index=&idx,first_state=make([]int,8)}
    for seed in ([]int{1,2,1}) {
        reached:=e.cleanup_flow(&search,idx.forward,[]int{e.cleanup_fact(seed,1)},{observations=observed})
        testing.expect_value(t,e.cleanup_reached_at(reached,5,1),seed==1)
        testing.expect_value(t,e.cleanup_reached_at(reached,6,1),seed==2)
        testing.expect_value(t,e.cleanup_reached_at(reached,7,3),seed==1)
        testing.expect(t,!e.cleanup_reached(reached,4))
    }
}

@test
store_frame_summaries_preserve_each_stores_origins_and_callers :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=14,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    // Two calls store different actuals. Their common callee has a nested
    // call, a recursive edge, and another input through shared storage.
    e.cleanup_link(&idx,1,3,20); e.cleanup_link(&idx,2,3,21)
    e.cleanup_link(&idx,3,10,30); e.cleanup_link(&idx,10,11)
    e.cleanup_link(&idx,11,10,31); e.cleanup_link(&idx,11,4,-30)
    e.cleanup_link(&idx,4,5,-20); e.cleanup_link(&idx,4,6,-21)
    idx.shared[9]=true; e.cleanup_link(&idx,8,9); e.cleanup_link(&idx,9,4)
    e.cleanup_link(&idx,5,7,kind=.Contains_Key)
    e.cleanup_link(&idx,6,7,kind=.Contains)
    facts:map[int]int
    for value in ([]int{1,2,8,10,11}) { facts[e.cleanup_fact(value,1)]=value }
    roles:=e.memory_allocation_roles(&idx,[]int{1,2,8,10,11})
    q:=e.Cleanup_Origin_Query{facts=facts,allocator=context.allocator}
    search:=e.Cleanup_Search{index=&idx,first_state=make([]int,idx.next+1)}
    options:=e.Cleanup_Flow_Options{backward=true,roles=roles,origins=&q}
    seeds:=[]int{e.cleanup_fact(5,1),e.cleanup_fact(6,1),e.cleanup_fact(7,3),e.cleanup_fact(7,2)}
    cached:e.Cleanup_Store_Summaries
    preparation:=q; preparation.prepare_stores=&cached
    prepare:=options; prepare.origins=&preparation
    probe:=e.Cleanup_Search{index=&idx,first_state=search.first_state}
    _=e.cleanup_flow(&probe,idx.backward,seeds,prepare,work_limit=1)
    testing.expect(t,probe.limited && !cached.ready && !search.limited)
    _=e.cleanup_flow(&search,idx.backward,seeds,prepare)
    if !testing.expect(t,cached.ready) { return }
    for seed,i in seeds {
        q.store_frames=nil
        _=e.cleanup_flow(&search,idx.backward,[]int{seed},options)
        direct:=q.result
        q.store_frames=&cached
        _=e.cleanup_flow(&search,idx.backward,[]int{seed},options)
        reused:=q.result
        testing.expect_value(t,1 in reused.frames,i==0 || i==2)
        testing.expect_value(t,2 in reused.frames,i==1 || i==3)
        testing.expect(t,8 in reused.frames && 10 in reused.frames)
        testing.expect_value(t,len(reused.frames),len(direct.frames))
        for alloc,wanted in direct.frames {
            got:=reused.frames[alloc]
            slice.sort(wanted[:]); slice.sort(got[:])
            testing.expect(t,slice.equal(wanted[:],got[:]))
        }
        testing.expect_value(t,len(reused.parents),len(direct.parents))
        for frame,wanted in direct.parents {
            got:=reused.parents[frame]
            counts:map[e.Cleanup_Caller]int
            for parent in wanted { counts[parent]+=1 }
            for parent in got { counts[parent]-=1 }
            for _,count in counts { testing.expect_value(t,count,0) }
        }
    }
    // A seed outside the prepared union and a caller-supplied smaller
    // budget both use the ordinary search.
    _=e.cleanup_flow(&search,idx.backward,[]int{e.cleanup_fact(1,1)},options)
    testing.expect(t,1 in q.result.frames && 2 not_in q.result.frames)
    _=e.cleanup_flow(&search,idx.backward,seeds[:1],options,work_limit=1)
    testing.expect(t,search.limited)
}

@test
record_copy_tracks_referents_and_keeps_explicit_scalar_field_accesses :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_record_copies"),&e.Config{})
    idx:=e.build_cleanup_index(&catalog)
    copied:map[string]bool
    direct:=false
    for access in idx.fields {
        name:=catalog.entries[access.entry].name
        if name=="snapshot" { copied[access.name]=true }
        if name=="inspect" && access.name=="geometry" { direct=true }
    }
    for field in ([]string{"samples","handles","encoded","payload"}) { testing.expectf(t,copied[field],"Missing copy of %s",field) }
    testing.expect(t,!copied["geometry"] && !copied["sequence"])
    testing.expect(t,direct)
    overview:=e.memory_overview(&idx,&catalog)
    testing.expect_value(t,len(overview.allocations),1)
    if len(overview.allocations)==1 { testing.expect_value(t,overview.allocations[0].fate,e.Memory_Fate.Released) }
}
