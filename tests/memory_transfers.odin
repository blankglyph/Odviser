package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

transfer_fixture :: proc(idx:^e.Cleanup_Index,n:int)->e.Cleanup_Search {
    idx.next=n
    idx.forward.allocator=context.allocator
    idx.backward.allocator=context.allocator
    return {index=idx,first_state=make([]int,n+1)}
}

@test
transfer_recursive_bindings :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for base in ([2]bool{true,false}) {
        idx:e.Cleanup_Index
        s:=transfer_fixture(&idx,40)
        cache:=e.Cleanup_Transfers{index=&idx,family=.Names}
        defer e.cleanup_transfer_destroy(&cache)
        // Two actuals, one shared formal. The mutual cycle A -> B -> A has
        // a result only if B can reach its base return. Two slots at call 1.
        e.cleanup_link(&idx,1,10,101)
        e.cleanup_link(&idx,2,10,102)
        e.cleanup_link(&idx,10,11,201)
        e.cleanup_link(&idx,11,10,202)
        if base { e.cleanup_link(&idx,11,12) }
        e.cleanup_link(&idx,12,13,-201)
        e.cleanup_link(&idx,13,14,-202)
        e.cleanup_link(&idx,13,20,-101)
        e.cleanup_link(&idx,13,21,-102)
        e.cleanup_link(&idx,13,22,-101)
        e.cleanup_link(&idx,10,15)
        idx.shared[15]=true
        e.cleanup_link(&idx,15,23)
        for v in ([4]int{2,1,2,1}) {
            result:=e.cleanup_transfer_flow(&cache,&s,[]int{e.cleanup_fact(v,1)})
            testing.expect(t,!s.limited && e.cleanup_reached(result,10) && e.cleanup_reached(result,11))
            testing.expect(t,.Unmatched not_in result[e.cleanup_fact(10,1)])
            testing.expect(t,.Unmatched in result[e.cleanup_fact(23,1)])
            testing.expect_value(t,e.cleanup_reached(result,14),base)
            testing.expect_value(t,e.cleanup_reached(result,20),base && v==1)
            testing.expect_value(t,e.cleanup_reached(result,21),base && v==2)
            testing.expect_value(t,e.cleanup_reached(result,22),base && v==1)
        }
        when e.MEMORY_TRANSFERS || e.VERIFY_TRANSFERS { testing.expect_value(t,len(cache.rows),2) }
    }
}

@test
transfer_allocator_roles_and_slices :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=transfer_fixture(&idx,20)
    e.cleanup_link(&idx,1,3,kind=.Contains_Key)
    e.cleanup_link(&idx,2,3,kind=.Contains)
    e.cleanup_link(&idx,3,4,10)
    e.cleanup_link(&idx,4,5,kind=.Extract_Key)
    e.cleanup_link(&idx,4,6,kind=.Extract)
    e.cleanup_link(&idx,5,7,-10)
    e.cleanup_link(&idx,6,8,-10)
    for excluded in ([2]int{5,0}) {
        relevant:=make([]bool,idx.next+1)
        for &v,i in relevant { v=i!=excluded }
        cache:=e.Cleanup_Transfers{index=&idx,family=.Interfaces,relevant=relevant}
        defer e.cleanup_transfer_destroy(&cache)
        for v in ([4]int{1,2,1,2}) {
            got:=e.cleanup_transfer_flow(&cache,&s,[]int{e.cleanup_fact(v,0)})
            testing.expect_value(t,e.cleanup_reached_at(got,7,0),v==1 && excluded==0)
            testing.expect_value(t,e.cleanup_reached_at(got,8,0),v==2)
            testing.expect(t,!e.cleanup_reached_at(got,7,1))
        }
    }
    back:=e.Cleanup_Transfers{index=&idx,family=.Ancestors}
    defer e.cleanup_transfer_destroy(&back)
    for _ in 0..<3 {
        got:=e.cleanup_transfer_flow(&back,&s,[]int{e.cleanup_fact(8,0)})
        testing.expect(t,e.cleanup_reached_at(got,2,0) && !e.cleanup_reached_at(got,1,0))
    }
}

@test
transfer_origin_identity_and_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=transfer_fixture(&idx,24)
    // Backward calls 101 and 102 enter the same returned value. The third
    // seed reaches both in reverse numeric order, requiring ordered replay.
    e.cleanup_link(&idx,10,1,-101)
    e.cleanup_link(&idx,10,2,-102)
    e.cleanup_link(&idx,2,3)
    e.cleanup_link(&idx,1,3)
    e.cleanup_link(&idx,11,10)
    e.cleanup_link(&idx,12,11)
    idx.uncertain_receiver[11]=true
    roles:=make([]u8,idx.next+1)
    for &v in roles { v=2 }
    facts:map[int]int
    facts[e.cleanup_fact(12,1)]=7
    for family in ([2]e.Transfer_Family{.Owner,.Owner_Exact}) {
        cache:=e.Cleanup_Transfers{index=&idx,family=family,roles=roles,facts=facts}
        defer e.cleanup_transfer_destroy(&cache)
        for seed in ([5]int{1,1,2,3,1}) {
            q:=e.Cleanup_Origin_Query{allocator=context.allocator}
            _=e.cleanup_transfer_flow(&cache,&s,[]int{e.cleanup_fact(seed,1)},&q)
            testing.expect(t,!s.limited && !q.result.limited)
            if family==.Owner_Exact { testing.expect(t,len(q.result.frames)==0); continue }
            entry:=e.cleanup_fact(10,1)
            testing.expect(t,slice.equal(q.result.frames[7][:],[]int{entry}))
            callers:=q.result.parents[entry]
            if seed==3 {
                testing.expect(t,slice.equal(callers,[]e.Cleanup_Caller{{0,102},{0,101}}))
            } else { testing.expect(t,len(callers)==1 && callers[0].call==100+seed) }
        }
    }
}

@test
transfer_limits_preserve_partial_frontier :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=transfer_fixture(&idx,4100)
    e.cleanup_link(&idx,1,3,101)
    e.cleanup_link(&idx,2,3,102)
    e.cleanup_link(&idx,3,4)
    e.cleanup_link(&idx,4,5,-101)
    e.cleanup_link(&idx,4,6,-102)
    for i in 6..<4099 { e.cleanup_link(&idx,i,i+1) }
    cache:=e.Cleanup_Transfers{index=&idx,family=.Names}
    defer e.cleanup_transfer_destroy(&cache)
    _=e.cleanup_transfer_flow(&cache,&s,[]int{e.cleanup_fact(1,1)})
    for limit in ([6]int{1,2,3,4095,4096,e.CLEANUP_FLOW_LIMIT}) {
        seed:=[]int{e.cleanup_fact(2,1)}
        s.limited=false
        got:=e.cleanup_transfer_flow(&cache,&s,seed,limit=limit)
        oracle:=e.Cleanup_Search{index=&idx,first_state=s.first_state}
        want:=e.cleanup_flow(&oracle,idx.forward,seed,work_limit=limit)
        testing.expect(t,s.limited==oracle.limited && len(got)==len(want))
        for fact,bits in want { testing.expect(t,fact in got && got[fact]==bits) }
        testing.expect_value(t,s.limited,limit<4097)
    }
    stop:=true; idx.stop=&stop
    s.limited=false
    _=e.cleanup_transfer_flow(&cache,&s,[]int{e.cleanup_fact(1,1)})
    testing.expect(t,s.limited)
}

@test
transfer_seeded_composition :: proc(t:^testing.T) {
    draw :: proc(state:^u32,n:int)->int {
        state^=state^*1664525+1013904223
        return int(state^>>8)%n
    }
    state:u32=20261210
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for graph in 0..<32 {
        mem.dynamic_arena_reset(&arena)
        idx:e.Cleanup_Index
        s:=transfer_fixture(&idx,16)
        for v in 1..=16 {
            if draw(&state,8)==0 { idx.shared[v]=true }
            for _ in 0..<3 {
                call:=draw(&state,7)-3
                if draw(&state,2)==0 { call=0 }
                kind:=e.Cleanup_Edge_Kind(draw(&state,8)) if call==0 else e.Cleanup_Edge_Kind.Flow
                e.cleanup_link(&idx,v,1+draw(&state,16),call,kind=kind)
            }
        }
        for family in ([3]e.Transfer_Family{.Names,.Ancestors,.Interfaces}) {
            cache:=e.Cleanup_Transfers{index=&idx,family=family}
            defer e.cleanup_transfer_destroy(&cache)
            backward:=family==.Ancestors
            edges:=idx.backward if backward else idx.forward
            for i in 0..<12 {
                seed:=[]int{e.cleanup_fact(1+draw(&state,16),1 if family==.Names else 0)}
                limit:=1+draw(&state,20) if i%3==0 else e.CLEANUP_FLOW_LIMIT
                s.limited=false
                got:=e.cleanup_transfer_flow(&cache,&s,seed,limit=limit)
                oracle:=e.Cleanup_Search{index=&idx}
                want:=e.cleanup_flow(&oracle,edges,seed,{backward=backward},limit)
                testing.expectf(t,s.limited==oracle.limited && len(got)==len(want),"graph %d family %v query %d",graph,family,i)
                for fact,bits in want { testing.expect(t,fact in got && got[fact]==bits) }
            }
        }
    }
}
