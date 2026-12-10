package main

import "core:mem"
import "core:testing"
import e "../../src/engine"

session :: proc(idx:^e.Cleanup_Index,n:int)->Session {
    idx.next=n
    idx.forward.allocator=context.allocator
    idx.backward.allocator=context.allocator
    mask:=make([]bool,n+1)
    for &v in mask { v=true }
    return {idx=idx,observed=mask,first=make([]int,n+1),storage=context.allocator}
}

hit :: proc(a:Answer,v:int,layer:=1)->bool {
    return .Reached in a.reached[e.cleanup_fact(v,layer)]
}

@test
matched_recursive_exits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for base in ([2]bool{false,true}) {
        idx:e.Cleanup_Index
        s:=session(&idx,30)
        // Callers 101 and 102 pass independent actuals to A. A calls B,
        // B calls A. Only the base edge can start a chain of returns.
        e.cleanup_link(&idx,1,10,101)
        e.cleanup_link(&idx,2,10,102)
        e.cleanup_link(&idx,10,11,201)
        e.cleanup_link(&idx,11,10,202)
        if base { e.cleanup_link(&idx,11,12) }
        e.cleanup_link(&idx,12,13,-201)
        e.cleanup_link(&idx,13,14,-202)
        e.cleanup_link(&idx,13,20,-101)
        e.cleanup_link(&idx,13,21,-102)
        e.cleanup_link(&idx,13,23,-101)
        e.cleanup_link(&idx,10,15)
        idx.shared[15]=true
        e.cleanup_link(&idx,15,22)
        for v in ([3]int{2,1,2}) {
            seed:=e.cleanup_fact(v,1)
            actual:=query(&s,seed)
            testing.expect(t,equal(actual,direct(&s,seed,e.CLEANUP_FLOW_LIMIT)))
            testing.expect(t,!actual.limited && hit(actual,10) && hit(actual,11))
            testing.expect(t,.Unmatched not_in actual.reached[e.cleanup_fact(10,1)])
            testing.expect(t,.Unmatched in actual.reached[e.cleanup_fact(22,1)])
            testing.expect_value(t,hit(actual,14),base)
            testing.expect_value(t,hit(actual,20),base && v==1)
            testing.expect_value(t,hit(actual,23),base && v==1)
            testing.expect_value(t,hit(actual,21),base && v==2)
        }
        testing.expect(t,s.stats.fallbacks==0 && s.stats.builds==2 && s.stats.hits==2)
        // Every saved return resolves to the exact original annotated arc.
        for input,row in s.rows {
            testing.expect(t,row.complete && row.input==input)
            for call,edges in row.exits {
                for link in edges {
                    edge:=e.cleanup_expand(e.cleanup_edges(idx.forward,e.cleanup_fact_value(link.from))[link.ordinal])
                    testing.expect(t,edge.call== -call && edge.to==e.cleanup_fact_value(link.target))
                }
            }
        }
    }
}

@test
role_separation_and_shared_return :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=session(&idx,12)
    e.cleanup_link(&idx,1,3,kind=.Contains_Key)
    e.cleanup_link(&idx,2,3,kind=.Contains)
    e.cleanup_link(&idx,3,4,10)
    e.cleanup_link(&idx,4,5,kind=.Extract_Key)
    e.cleanup_link(&idx,4,6,kind=.Extract)
    e.cleanup_link(&idx,5,7,-10)
    e.cleanup_link(&idx,6,8,-10)
    for v in 1..=2 {
        seed:=e.cleanup_fact(v,1)
        actual:=query(&s,seed)
        testing.expect(t,equal(actual,direct(&s,seed,e.CLEANUP_FLOW_LIMIT)))
        testing.expect(t,hit(actual,7)==(v==1) && hit(actual,8)==(v==2))
    }
    testing.expect(t,s.stats.builds==2 && s.stats.fallbacks==0)
}

@test
decline_before_dominance_or_limit :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=session(&idx,4097)
    for i in 1..<4097 { e.cleanup_link(&idx,i,i+1) }
    for v in ([2]int{2,1}) {
        seed:=e.cleanup_fact(v,1)
        a:=query(&s,seed)
        testing.expect(t,equal(a,direct(&s,seed,e.CLEANUP_FLOW_LIMIT)))
        testing.expect(t,!a.limited && hit(a,4097))
        testing.expect_value(t,s.stats.fallbacks,2-v)
    }
    seed:=e.cleanup_fact(1,1)
    limited:=query(&s,seed,3)
    testing.expect(t,limited.limited && equal(limited,direct(&s,seed,3)))
    testing.expect_value(t,s.stats.fallbacks,2)
    stop:=true
    idx.stop=&stop
    _,ok:=try_summary(&s,seed,e.CLEANUP_FLOW_LIMIT)
    testing.expect(t,!ok)
}

@test
partial_row_never_reused :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=session(&idx,8)
    e.cleanup_link(&idx,1,2,3)
    e.cleanup_link(&idx,2,3)
    e.cleanup_link(&idx,3,4,-3)
    s.stats.states=MAX_CACHED_STATES-1
    for _ in 0..<2 {
        seed:=e.cleanup_fact(1,1)
        actual:=query(&s,seed)
        testing.expect(t,s.disabled && hit(actual,4) && equal(actual,direct(&s,seed,e.CLEANUP_FLOW_LIMIT)))
    }
    testing.expect_value(t,s.stats.fallbacks,2)
}

@test
distinct_provenance_on_parallel_edges :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    s:=session(&idx,12)
    e.cleanup_link(&idx,1,2,7)
    for i in 1..=2 {
        append(&idx.evidence,{kind=.Argument,call=8,site={source={file="calls.odin",line=i}}})
        e.cleanup_link(&idx,2,3,8,evidence=i)
    }
    append(&idx.evidence,{kind=.Result,call=8,site={source={file="callee.odin",line=5}}})
    e.cleanup_link(&idx,3,4,-8,evidence=3)
    e.cleanup_link(&idx,4,5,-7)
    answer:=query(&s,e.cleanup_fact(1,1))
    testing.expect(t,hit(answer,5))
    links:=s.rows[e.cleanup_fact(2,1)].children
    testing.expect_value(t,len(links),2)
    for link,i in links {
        original:=e.cleanup_expand(e.cleanup_edges(idx.forward,2)[link.ordinal])
        testing.expect_value(t,idx.evidence[original.evidence-1].site.source.line,i+1)
    }
    exit:=s.rows[e.cleanup_fact(3,1)].exits[8][0]
    original:=e.cleanup_expand(e.cleanup_edges(idx.forward,3)[exit.ordinal])
    testing.expect_value(t,idx.evidence[original.evidence-1].site.source.file,"callee.odin")
}

@test
differential_cyclic_graphs :: proc(t:^testing.T) {
    // Deliberately include unbalanced returns, multiple targets, shared
    // nodes and duplicate arcs. These stress the graph contract independently
    // of the shape the source front end happens to produce today.
    draw :: proc(state:^u32,n:int)->int {
        state^=state^*1664525+1013904223
        return int(state^>>8)%n
    }
    state:u32=20261210
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for graph in 0..<64 {
        mem.dynamic_arena_reset(&arena)
        idx:e.Cleanup_Index
        s:=session(&idx,20)
        for v in 1..=20 {
            s.observed[v]=draw(&state,3)!=0
            if draw(&state,8)==0 { idx.shared[v]=true }
            for _ in 0..<3 {
                call:=draw(&state,7)-3
                if draw(&state,2)==0 { call=0 }
                kind:=e.Cleanup_Edge_Kind(draw(&state,8)) if call==0 else e.Cleanup_Edge_Kind.Flow
                e.cleanup_link(&idx,v,1+draw(&state,20),call,kind=kind)
            }
        }
        for i in 0..<12 {
            seed:=e.cleanup_fact(1+draw(&state,20),1)
            limit:=1+draw(&state,20) if i%3==0 else e.CLEANUP_FLOW_LIMIT
            got:=query(&s,seed,limit)
            want:=direct(&s,seed,limit)
            testing.expectf(t,equal(got,want),"graph %d seed %d limit %d",graph,seed,limit)
        }
    }
}
