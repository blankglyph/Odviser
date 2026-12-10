package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
trace_indexes_respect_graph_call_and_frame :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    cache:=e.Memory_Trace_Cache{allocator=context.allocator}
    graphs:[2]e.Cleanup_Origins
    for &g,i in graphs {
        for id in 1..=3 {
            parents:[dynamic]e.Cleanup_Caller
            for j in 0..<300 {
                append(&parents,{1+j%7+id*100+i*1000,1+j%4})
            }
            if id==2 { append(&parents,{0,3}) }
            g.parents[id]=parents[:]
        }
    }
    for &g in graphs {
        for frames in ([][]int{{1},{2},{3,1,2},{1,0,2},{1,1,3},{}}) {
            for call in 1..=5 {
                direct:=e.memory_frames_at_call(frames,&g,call)
                indexed:=e.memory_frames_at_call(frames,&g,call,&cache)
                testing.expect(t,slice.equal(direct,indexed))
            }
        }
    }
    testing.expect_value(t,cache.indexed,1802)
}

@test
trace_condition_cache_preserves_binding_and_work :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    cache:=e.Memory_Trace_Cache{allocator=context.allocator}
    p:=e.cleanup_decision(&idx.conditions,1,e.GUARD_FALSE,e.GUARD_TRUE)
    idx.boolean_args[{2,1}]=e.GUARD_TRUE
    idx.boolean_args[{3,1}]=e.GUARD_FALSE
    testing.expect_value(t,e.memory_trace_guard(&cache,&idx,p,2),e.GUARD_TRUE)
    testing.expect_value(t,e.memory_trace_guard(&cache,&idx,p,3),e.GUARD_FALSE)
    testing.expect_value(t,e.memory_trace_guard(&cache,&idx,-p,2),e.GUARD_FALSE)
    testing.expect_value(t,len(cache.guards),3)
    work:=0
    idx.conditions.work=&work
    _=e.memory_trace_guard(&cache,&idx,-p,3)
    testing.expect_value(t,len(cache.guards),3)
    idx.conditions.work=nil; idx.conditions.limited=true
    _=e.memory_trace_guard(&cache,&idx,-p,3)
    testing.expect_value(t,len(cache.guards),3)
}

@test
name_slice_masks_match_separate_searches :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=150,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    for i in 1..=64 {
        e.cleanup_link(&idx,1,i+1,i)
        e.cleanup_link(&idx,i+1,i+65,-i)
        if i%3==0 { e.cleanup_link(&idx,i+65,i+1,kind=.Contains_Key) }
        if i%2==0 { e.cleanup_link(&idx,i+1,131); e.cleanup_link(&idx,131,i+1) }
    }
    requests:=make([]e.Memory_Name_Request,64)
    for &r,i in requests { r.results=make([]int,2); r.results[0]=66+i; r.results[1]=66+(7*i)%64 }
    masks:=e.memory_name_slices(&idx,requests)
    for r,i in requests {
        direct:=e.memory_graph_slice(idx.backward,r.results,idx.next)
        for present,id in direct { testing.expect_value(t,masks[id] & (u64(1)<<uint(i))!=0,present) }
        for limit in ([4]int{1,7,64,e.CLEANUP_FLOW_LIMIT}) {
            a,b:=e.Cleanup_Search{index=&idx},e.Cleanup_Search{index=&idx}
            seeds:=[]int{e.cleanup_fact(1,1),e.cleanup_fact(129,1)}
            want:=e.cleanup_flow(&a,idx.forward,seeds,{relevant=direct},limit)
            got:=e.cleanup_flow(&b,idx.forward,seeds,{partitions=masks,partition=u64(1)<<uint(i)},limit)
            testing.expect(t,a.limited==b.limited && len(got)==len(want))
            for fact,hits in want { testing.expect(t,fact in got && got[fact]==hits) }
        }
    }
    stop:=true; idx.stop=&stop
    testing.expect(t,e.memory_name_slices(&idx,requests)==nil)
}

@test
name_batch_retains_slot_order_and_discard :: proc(t:^testing.T) {
    arena,work:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    mem.dynamic_arena_init(&work); defer mem.dynamic_arena_destroy(&work)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=5000,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    for i in 1..<4500 { e.cleanup_link(&idx,i,i+1) }
    idx.call_result_names[5000]="other"; idx.call_result_names[4499]="first"; idx.call_result_names[4500]="second"
    extras:[dynamic]int; append(&extras,4499,4500); idx.additional_results[5000]=extras
    o:e.Memory_Overview
    s:=e.Cleanup_Search{index=&idx,first_state=make([]int,idx.next+1)}
    pending:=make([dynamic]e.Memory_Name_Request)
    for i in 0..<65 {
        append(&idx.allocations,{value=1})
        a:e.Memory_Allocation
        append(&a.outcomes,{call=5000},{call=5000,result="_"})
        append(&o.allocations,a)
        mem.dynamic_arena_reset(&work)
        context.allocator=mem.dynamic_arena_allocator(&work)
        e.memory_name_results(&s,idx.allocations[i],a.outcomes[:],i,&pending)
    }
    testing.expect_value(t,len(pending),65)
    e.memory_name_retries(&s,&o,pending[:],&work)
    testing.expect(t,!s.limited)
    for a in o.allocations {
        testing.expect_value(t,a.outcomes[0].result,"first")
        testing.expect_value(t,a.outcomes[1].result,"_")
    }
}

@test
trace_retains_only_complete_evidence :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for depth in e.MEMORY_EVIDENCE_CALL_DEPTH..=e.MEMORY_EVIDENCE_CALL_DEPTH+1 {
        idx:e.Cleanup_Index
        callers:map[int][dynamic]int
        origins:e.Cleanup_Origins
        for call in 1..=depth {
            idx.call_sites[call]={entry=call+1}
            _,list,_,_:=map_entry(&callers,call); append(list,call)
            origins.parents[call]=make([]e.Cleanup_Caller,1)
            origins.parents[call][0]={0 if call==depth else call+1,call}
        }
        s:=e.Cleanup_Search{index=&idx}
        cache:=e.Memory_Trace_Cache{allocator=context.allocator}
        graphs:=#partial e.Memory_Trace_Graphs{.Release=&origins}
        frames:=#partial e.Memory_Trace_Frames{.Allocator={0},.Owner={0},.Release={1}}
        for group in 0..<2 {
            items:=e.memory_trace_outcomes(&s,callers,1,group,.Context,true,graphs,frames,false,context.allocator,cache=&cache)
            testing.expect_value(t,len(items),1)
            testing.expect_value(t,items[0].call,depth)
            testing.expect_value(t,items[0].allocator,group)
            testing.expect(t,items[0].fate==.Released)
            testing.expect_value(t,items[0].limited,depth>e.MEMORY_EVIDENCE_CALL_DEPTH)
            n:=0
            for p:=items[0].path;p!=nil;p=p.outer { n+=1; testing.expect_value(t,p.call,n) }
            testing.expect_value(t,n,0 if items[0].limited else depth)
        }
    }
}

@test
trace_hash_collision_preserves_both_fates :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    callers:map[int][dynamic]int
    for call in 3..=5 {
        idx.call_sites[call]={entry=2}
        _,list,_,_:=map_entry(&callers,1); append(list,call)
    }
    idx.call_sites[6]={entry=7}
    _,next,_,_:=map_entry(&callers,2); append(next,6)
    // [1,62] and [2,31] have the same length and base-31 hash.
    // The third call repeats the first state and must keep its witness.
    origins:e.Cleanup_Origins
    origins.parents[10]=[]e.Cleanup_Caller{{1,3},{62,3},{2,4},{31,4},{1,5},{62,5}}
    origins.parents[1]=[]e.Cleanup_Caller{{0,6}}
    s:=e.Cleanup_Search{index=&idx}
    graphs:=#partial e.Memory_Trace_Graphs{.Release=&origins}
    frames:=#partial e.Memory_Trace_Frames{.Allocator={0},.Owner={0},.Release={10}}
    items:=e.memory_trace_outcomes(&s,callers,1,0,.Context,true,graphs,frames,false,context.allocator)
    testing.expect_value(t,len(items),2)
    if len(items)!=2 { return }
    testing.expect(t,items[0].fate==.Released && items[1].fate==.Unreleased)
    for x,i in items {
        testing.expect(t,x.path!=nil && x.path.call==3+i && x.path.outer!=nil && x.path.outer.call==6)
        testing.expect(t,!x.limited)
    }
}
