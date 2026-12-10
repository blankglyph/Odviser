package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"
import e "../../src/engine"

Mode :: enum { Direct, Memo, Summary, Check }
Result :: struct {
    first_ns,repeat_ns,retained_bytes:i64,
    hits,limited,checks,memo_hits,verified_links:int,
    stats:Stats,
}
Report :: struct {
    index_ns:i64,
    allocations,seeds,values:int,
    index_incomplete:bool,
    direct,memo,summary,validation:Result,
}

equal :: proc(a,b:Answer)->bool {
    if a.limited!=b.limited || len(a.reached)!=len(b.reached) { return false }
    for fact,hits in a.reached {
        if fact not_in b.reached || b.reached[fact]!=hits { return false }
    }
    return true
}

run :: proc(idx:^e.Cleanup_Index,mask:[]bool,seeds:[]int,mode:Mode)->(result:Result) {
    heap:=runtime.heap_allocator()
    tracker:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker,heap,heap)
    defer {
        assert(tracker.current_memory_allocated==0)
        mem.tracking_allocator_destroy(&tracker)
    }
    backing:=mem.tracking_allocator(&tracker)
    cache,temp:mem.Dynamic_Arena
    mem.dynamic_arena_init(&cache,backing,backing); defer mem.dynamic_arena_destroy(&cache)
    mem.dynamic_arena_init(&temp,heap,heap); defer mem.dynamic_arena_destroy(&temp)
    s:=Session{idx=idx,observed=mask,first=make([]int,idx.next+1,heap),storage=mem.dynamic_arena_allocator(&cache)}
    defer delete(s.first,heap)
    memo:map[int]Answer
    for pass in 0..<3 {
        start:=time.tick_now()
        for seed in seeds {
            mem.dynamic_arena_reset(&temp)
            context.allocator=mem.dynamic_arena_allocator(&temp)
            answer:Answer
            switch mode {
            case .Direct: answer=direct(&s,seed,e.CLEANUP_FLOW_LIMIT)
            case .Memo:
                if prior,ok:=memo[seed]; ok { answer=prior; result.memo_hits+=1 }
                else {
                    context.allocator=s.storage
                    answer=direct(&s,seed,e.CLEANUP_FLOW_LIMIT)
                    memo[seed]=answer
                }
            case .Summary: answer=query(&s,seed)
            case .Check:
                expected:=direct(&s,seed,e.CLEANUP_FLOW_LIMIT)
                answer=query(&s,seed)
                if prior,ok:=memo[seed]; ok {
                    if !equal(prior,expected) { fmt.eprintln("Memo difference at seed",seed); os.exit(5) }
                } else {
                    context.allocator=s.storage
                    memo[seed]=direct(&s,seed,e.CLEANUP_FLOW_LIMIT)
                    if !equal(memo[seed],expected) { os.exit(5) }
                }
                if !equal(expected,answer) { fmt.eprintln("Difference at seed",seed,"pass",pass); os.exit(5) }
                result.checks+=1
            }
            result.hits+=len(answer.reached)
            if answer.limited { result.limited+=1 }
        }
        elapsed:=i64(time.tick_since(start))
        if pass==0 { result.first_ns=elapsed }
        else { result.repeat_ns+=elapsed }
    }
    if mode==.Check && !s.disabled {
        for _,row in s.rows {
            if !row.complete { os.exit(8) }
            for link in row.children {
                edge:=e.cleanup_expand(e.cleanup_edges(idx.forward,e.cleanup_fact_value(link.from))[link.ordinal])
                if edge.call<=0 || edge.to!=e.cleanup_fact_value(link.target) || edge.evidence>len(idx.evidence) { os.exit(8) }
                result.verified_links+=1
            }
            for call,links in row.exits {
                for link in links {
                    edge:=e.cleanup_expand(e.cleanup_edges(idx.forward,e.cleanup_fact_value(link.from))[link.ordinal])
                    if edge.call!= -call || edge.to!=e.cleanup_fact_value(link.target) || edge.evidence>len(idx.evidence) { os.exit(8) }
                    result.verified_links+=1
                }
            }
        }
    }
    result.retained_bytes=tracker.current_memory_allocated
    result.stats=s.stats
    return
}

main :: proc() {
    if len(os.args)!=3 { os.exit(2) }
    order,ok:=strconv.parse_int(os.args[2])
    if !ok || order<0 || order>2 { os.exit(2) }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path(os.args[1])
    start:=time.tick_now()
    c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
    for d in c.diagnostics { if !d.warning { fmt.eprintln(d.message); os.exit(3) } }
    idx:=e.build_cleanup_index(&c)
    report:=Report{index_ns=i64(time.tick_since(start)),values=idx.next,
                   allocations=len(idx.allocations),index_incomplete=e.memory_index_incomplete(&idx)}
    mask:=make([]bool,idx.next+1)
    for r in idx.releases { mask[r.value]=true; mask[r.evidence]=true }
    for r in idx.stores { mask[r.value]=true }
    for r in idx.reads { mask[r.value]=true }
    for id in idx.results { mask[id]=true }
    for id in idx.call_result_names { mask[id]=true }
    seeds:[dynamic]int
    seen:map[int]bool
    for a in idx.allocations {
        if a.value==0 || seen[a.value] { continue }
        seen[a.value]=true
        append(&seeds,e.cleanup_fact(a.value,1))
    }
    report.seeds=len(seeds)
    if len(seeds)==0 { fmt.eprintln("No allocation seeds"); os.exit(4) }
    results:=[3]^Result{&report.direct,&report.memo,&report.summary}
    for i in 0..<3 {
        j:=(i+order)%3
        results[j]^=run(&idx,mask,seeds[:],Mode(j))
    }
    report.validation=run(&idx,mask,seeds[:],.Check)
    for r in results {
        if r.hits!=report.validation.hits || r.limited!=report.validation.limited { os.exit(6) }
    }
    data,err:=json.marshal(report)
    if err!=nil { os.exit(7) }
    fmt.println(string(data))
}
