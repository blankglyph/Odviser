package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

// Check the queue boundary as well as the final result. Even a truncated
// walk can contribute evidence from queued but unexpanded states.
check_store_plan :: proc(t:^testing.T,idx:^e.Cleanup_Index,roots,seeds:[]int,limits:[]int,covered:[]u16=nil) {
    facts:map[int]int
    for root,i in roots { facts[e.cleanup_fact(root,1)]=i }
    roles:=e.memory_allocation_roles(idx,roots)
    plan:=e.cleanup_compile_stores(idx,seeds,roles,facts,covered)
    defer e.cleanup_destroy_store_plan(&plan)
    if !testing.expect(t,plan.ready) { return }
    for use_common in ([]bool{false,true}) {
        if use_common && covered==nil { continue }
        for limit in limits {
            reference:=e.Cleanup_Search{index=idx,first_state=make([]int,idx.next+1)}
            q:=e.Cleanup_Origin_Query{facts=facts,allocator=context.allocator}
            opts:=e.Cleanup_Flow_Options{backward=true,roles=roles,origins=&q}
            if use_common { opts.covered=covered }
            _=e.cleanup_flow(&reference,idx.backward,seeds,opts,limit)
            got,limited,visited:=e.cleanup_store_origins(idx,&plan,seeds,use_common,limit)
            testing.expect_value(t,limited,reference.limited)
            testing.expect_value(t,visited,q.visited)
            testing.expect_value(t,len(got.frames),len(q.result.frames))
            testing.expect_value(t,len(got.parents),len(q.result.parents))
            for k,frames in q.result.frames {
                testing.expect(t,slice.equal(frames[:],got.frames[k][:]))
            }
            for k,parents in q.result.parents {
                testing.expect(t,slice.equal(parents,got.parents[k]))
            }
        }
    }
}

@test
store_plan_preserves_calls_roles_and_budgets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=32,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    // Matched and unmatched returns, nested recursion, repeated caller
    // evidence, shared resets and the same descriptor in different roles.
    e.cleanup_link(&idx,1,3,20); e.cleanup_link(&idx,2,3,21)
    e.cleanup_link(&idx,3,10,30); e.cleanup_link(&idx,10,11)
    e.cleanup_link(&idx,11,10,31); e.cleanup_link(&idx,11,4,-30)
    e.cleanup_link(&idx,4,5,-20); e.cleanup_link(&idx,4,6,-21)
    e.cleanup_link(&idx,4,5,-20)
    // Call 84 shares a route mask bit with 20 but has no matching return.
    e.cleanup_link(&idx,8,3,84)
    idx.shared[9]=true; e.cleanup_link(&idx,8,9); e.cleanup_link(&idx,9,4)
    e.cleanup_link(&idx,5,7,kind=.Contains_Key)
    e.cleanup_link(&idx,6,7,kind=.Contains)
    covered:=make([]u16,idx.next+1); covered[9]=2; covered[8]=2
    roots:=[]int{1,2,8,10,11}
    limits:=[]int{1,2,3,4,5,6,7,8,9,10,16,e.CLEANUP_FLOW_LIMIT}
    for layer in 1..=3 { check_store_plan(t,&idx,roots,[]int{e.cleanup_fact(7,layer)},limits,covered) }
    check_store_plan(t,&idx,roots,[]int{e.cleanup_fact(5,1),e.cleanup_fact(6,1)},limits,covered)
}

@test
store_plan_preserves_open_frame_threshold :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=5500,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    for i in 10..<5010 {
        e.cleanup_link(&idx,i,1,-i)
        e.cleanup_link(&idx,2,i)
    }
    e.cleanup_link(&idx,2,1)
    e.cleanup_link(&idx,3,2,7000)
    check_store_plan(t,&idx,[]int{2,3},[]int{e.cleanup_fact(1,1)},[]int{4095,4096,4097,5200,e.CLEANUP_FLOW_LIMIT})
}

@test
store_batch_preserves_order_and_shared_origins :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=12,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    idx.shared[4]=true
    e.cleanup_link(&idx,1,4); e.cleanup_link(&idx,4,5); e.cleanup_link(&idx,2,5)
    e.cleanup_link(&idx,3,6)
    owner:e.Memory_Owner
    for value,i in ([]int{5,6,5,0,6}) {
        append(&idx.stores,{value=value}); append(&owner.stores,i)
    }
    owners:=[]e.Memory_Owner{owner}
    search:=e.Cleanup_Search{index=&idx,first_state=make([]int,idx.next+1)}
    facts:map[int]int
    for i in 1..=3 { facts[e.cleanup_fact(i,1)]=i }
    roles:=e.memory_allocation_roles(&idx,[]int{1,2,3})
    q:=e.Cleanup_Origin_Query{facts=facts,allocator=context.allocator}
    opts:=e.Cleanup_Flow_Options{backward=true,roles=roles,origins=&q}
    common:=e.cleanup_common_origins(&search,opts,e.cleanup_fact(4,1),owners,0,context.allocator)
    inputs:=e.Memory_Search_Inputs{index=&idx,store_roles=roles,store_facts=facts,common=&common}
    for n in ([]int{1,3}) {
        outputs:=make([]mem.Dynamic_Arena,n)
        for &output in outputs { mem.dynamic_arena_init(&output) }
        defer for &output in outputs { mem.dynamic_arena_destroy(&output) }
        results:=e.memory_prepare_store_searches(&search,&inputs,owners,0,outputs,context.allocator)
        testing.expect_value(t,len(results),5)
        for r,i in results {
            testing.expect(t,!r.limited)
            testing.expect_value(t,1 in r.origins.frames,i==0 || i==2)
            testing.expect_value(t,2 in r.origins.frames,i==0 || i==2)
            testing.expect_value(t,3 in r.origins.frames,i==1 || i==4)
        }
    }
}

@test
owner_terminal_and_caller_fates_match_trace :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    search:=e.Cleanup_Search{index=&idx}
    origins:e.Cleanup_Origins
    origins.parents[7]=[]e.Cleanup_Caller{{0,1}}
    callers:map[int][dynamic]int
    calls:[dynamic]int; append(&calls,1); callers[1]=calls
    idx.call_sites[1]={entry=2}
    graphs:e.Memory_Trace_Graphs
    for &g in graphs { g=&origins }
    for mask in 0..<81 {
        n:=mask
        frames:e.Memory_Trace_Frames; frames[.Store]=e.MEMORY_OPEN_FRAME[:]
        for trace in ([]e.Memory_Fate_Trace{.Allocator,.Owner,.Release,.Possible}) {
            if n%3==1 { frames[trace]=[]int{7} }
            if n%3==2 { frames[trace]=e.MEMORY_OPEN_FRAME[:] }
            n/=3
        }
        expected:bit_set[e.Memory_Fate]
        for x in e.memory_trace_outcomes(&search,callers,1,0,.Context,true,graphs,frames,false) { expected+={x.fate} }
        testing.expect_value(t,e.memory_owner_fates(&search,callers,1,0,graphs,frames),expected)
    }
}

@test
store_index_declines_unrepresentable_edges :: proc(t:^testing.T) {
    when size_of(int)>4 {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        idx:=e.Cleanup_Index{next=2,forward={allocator=context.allocator},backward={allocator=context.allocator}}
        e.cleanup_link(&idx,1,2,-(int(max(i32))+1))
        roles:=e.memory_allocation_roles(&idx,[]int{1})
        plan:=e.cleanup_compile_stores(&idx,[]int{e.cleanup_fact(2,1)},roles,nil)
        testing.expect(t,!plan.ready)
        e.cleanup_destroy_store_plan(&plan)
        testing.expect(t,len(plan.nodes)==0)
    }
}
