package engine

import "core:mem"
import "core:slice"

// Each table belongs to a single serial batch on a frozen graph. The
// direction, filters and origin dictionary are fixed for its entire life.
// Only the layered entry fact varies. No table survives the batch or enters
// a cache snapshot.
MEMORY_TRANSFERS :: #config(ODVISER_MEMORY_TRANSFERS,false)
VERIFY_TRANSFERS :: #config(ODVISER_VERIFY_TRANSFERS,false)
TRANSFER_PREFIX :: 4096 // before cleanup_walk installs open-frame dominance
TRANSFER_SPACE :: 65536 // retained facts and call/return occurrences per batch

Transfer_Family :: enum { Names, Ancestors, Interfaces, Owner, Owner_Exact }
Cleanup_Transfers :: struct {
    index:^Cleanup_Index,
    family:Transfer_Family,
    relevant:[]bool,
    roles:[]u8,
    facts:map[int]int,
    rows:map[int]^Transfer_Row,
    arena:mem.Dynamic_Arena,
    backing:Bench_Backing,
    used:int,
    recent:[256]int, // admission only, always compare the complete entry fact
    started:bool,
}
Transfer_Row :: struct {
    facts,shared:[dynamic]int,
    children:[dynamic]Cleanup_Caller, // entry here is the child's layered input
    exits:map[int][dynamic]int, // exact call site -> all returning facts
    arcs:int,
}
Transfer_Attempt :: struct {
    batch:^Cleanup_Transfers,
    applied:map[int]bool,
    entries:[dynamic]int,
    count,bound,arcs:int,
    retry:bool,
}

cleanup_transfer_destroy :: proc(b:^Cleanup_Transfers) {
    if !b.started { return }
    when MEMORY_BENCH { bench_add(.transfer_arena_bytes,int(bench_region(&b.backing).peak)) }
    mem.dynamic_arena_destroy(&b.arena)
    when MEMORY_BENCH { bench_release(&b.backing) }
    b^={}
}

// Learn only from an ordinary completed fixed point. Cold rows from one
// search form a closed set, including recursive cycles. Never publish a
// partial group, or copy data out of the scratch arena by reference.
cleanup_transfer_learn :: proc(b:^Cleanup_Transfers,f:^Cleanup_Flow_State,edges:Cleanup_Graph) {
    if len(f.callers)==0 || b.used>=TRANSFER_SPACE { return }
    clock:=bench_now(); defer bench_end(.transfer_build,clock)
    size:=len(f.work)
    keys:=make([dynamic]int,0,len(f.callers))
    for target,list in f.callers {
        if f.trace_origins && len(list)>1 { return }
        size+=len(list)
        if size>TRANSFER_SPACE-b.used { return }
        append(&keys,target)
    }
    for _,list in f.returns {
        size+=len(list)
        if size>TRANSFER_SPACE-b.used { return }
    }
    if cleanup_stopping(b.index) { return }
    slice.sort(keys[:])
    // A receiver-heavy project can produce thousands of one-use origin
    // rows. Train on a second visit from an open caller. Collisions only
    // affect admission. Closed descendants are always stored together.
    if f.trace_origins {
        repeated:=false
        for target in keys {
            if f.callers[target][0].entry!=0 { continue }
            slot:=cleanup_fact_value(target)%len(b.recent)
            if b.recent[slot]==target { repeated=true }
            b.recent[slot]=target
        }
        if !repeated { bench_add(.transfer_one_off,1); return }
    }
    if !b.started {
        heap:=bench_backing(&b.backing)
        mem.dynamic_arena_init(&b.arena,heap,heap)
        b.started=true
    }
    context.allocator=mem.dynamic_arena_allocator(&b.arena)
    b.used+=size
    for target in keys { b.rows[target]=new(Transfer_Row) }
    for pair in f.work {
        entry,fact:=pair[0],pair[1]
        if entry==0 { continue }
        row:=b.rows[entry]
        append(&row.facts,fact)
        value:=cleanup_fact_value(fact)
        if b.family==.Owner_Exact && b.index.uncertain_receiver[value] { continue }
        if b.index.shared[value] { append(&row.shared,fact) }
        else { when MEMORY_BENCH { row.arcs+=len(cleanup_edges(edges,value).arcs) } }
    }
    for target in keys {
        for c in f.callers[target] {
            if c.entry!=0 { append(&b.rows[c.entry].children,{target,c.call}) }
        }
        for exit in f.returns[target] {
            _,list,_,_:=map_entry(&b.rows[target].exits,exit.call)
            append(list,exit.target)
        }
    }
    bench_add(.transfer_rows,len(keys))
}

// Apply existential observations once per entry, but resume the caller
// separately on every invocation. Child returns have already been solved
// inside the enclosing row. Preserve each child caller for origin proofs.
cleanup_transfer_apply :: proc(a:^Transfer_Attempt,f:^Cleanup_Flow_State,input:int) {
    if input in a.applied { return }
    start:=len(a.entries)
    a.applied[input]=true
    append(&a.entries,input)
    for head:=start;head<len(a.entries);head+=1 {
        entry:=a.entries[head]
        row:=a.batch.rows[entry]
        a.count+=len(row.facts)
        if len(f.work)+a.count>a.bound || cleanup_stopping(a.batch.index) { a.retry=true; return }
        when MEMORY_BENCH { a.arcs+=row.arcs }
        if !f.trace_origins {
            for fact in row.facts {
                hits:=f.reached[fact]; hits+={.Reached}; f.reached[fact]=hits
            }
        }
        for fact in row.shared { cleanup_propagate(f,0,fact) }
        for child in row.children {
            if f.trace_origins {
                _,list,_,_:=map_entry(&f.callers,child.entry)
                append(list,Cleanup_Caller{entry,child.call})
            }
            if child.entry not_in a.applied {
                a.applied[child.entry]=true
                append(&a.entries,child.entry)
            }
        }
    }
}

// There is no observable traversal order for a hit map. Origin lists do
// expose order. Accept a reordered walk only if every list is a singleton.
cleanup_transfer_finish :: proc(a:^Transfer_Attempt,f:^Cleanup_Flow_State,edges:Cleanup_Graph) {
    if len(f.work)>a.bound-a.count { a.retry=a.count>0; return }
    if a.count==0 {
        cleanup_transfer_learn(a.batch,f,edges)
        return
    }
    if f.trace_origins {
        for _,parents in f.callers {
            if len(parents)>1 { a.retry=true; bench_add(.transfer_order_declines,1); return }
        }
        for entry in a.entries {
            for fact in a.batch.rows[entry].facts { append(&f.work,[2]int{entry,fact}) }
        }
        seen:map[int]bool
        for pair in f.work {
            if id,ok:=a.batch.facts[pair[1]]; ok {
                if seen[id] { a.retry=true; bench_add(.transfer_order_declines,1); return }
                seen[id]=true
            }
        }
    }
    bench_add(.transfer_hits,1)
    bench_add(.transfer_entries,len(a.entries))
    bench_add(.transfer_avoided_states,a.count)
    bench_add(.transfer_avoided_edges,a.arcs)
    switch a.batch.family {
    case .Names: bench_add(.transfer_names,1)
    case .Interfaces: bench_add(.transfer_interfaces,1)
    case .Ancestors: bench_add(.transfer_ancestors,1)
    case .Owner,.Owner_Exact: bench_add(.transfer_owners,1)
    }
}

cleanup_transfer_flow :: proc(b:^Cleanup_Transfers,s:^Cleanup_Search,seeds:[]int,
                               q:^Cleanup_Origin_Query=nil,limit:=CLEANUP_FLOW_LIMIT,
                               profile:=Bench_Allocation.None,owner:= -1)->Cleanup_Reached {
    idx:=b.index
    assert(s.index==idx)
    backward:=b.family==.Ancestors || b.family==.Owner || b.family==.Owner_Exact
    graph:=idx.backward if backward else idx.forward
    assert((q!=nil)==(b.family==.Owner || b.family==.Owner_Exact))
    if q!=nil { q^={facts=b.facts,allocator=q.allocator} }
    options:=Cleanup_Flow_Options{backward=backward,relevant=b.relevant,origins=q,roles=b.roles,
                                 definite_receivers=b.family==.Owner_Exact}
    when !MEMORY_TRANSFERS && !VERIFY_TRANSFERS {
        return cleanup_flow(s,graph,seeds,options,limit,profile,owner)
    } else {
        bench_add(.transfer_queries,1)
        a:=Transfer_Attempt{batch=b,bound=min(limit,TRANSFER_PREFIX,CLEANUP_FLOW_LIMIT)}
        local:=Cleanup_Search{index=idx,first_state=s.first_state}
        result:=cleanup_walk(&local,graph,seeds,options,limit,profile,owner,false,true,false,&a)
        if a.retry {
            bench_add(.transfer_retries,1)
            delete(result)
            if cleanup_stopping(idx) {
                s.limited=true
                if q!=nil { q.result={limited=true} }
                return nil
            }
            retry_clock:=bench_now(); defer bench_end(.transfer_fallback,retry_clock)
            return cleanup_flow(s,graph,seeds,options,limit,profile,owner)
        }
        when VERIFY_TRANSFERS {
            if !cleanup_stopping(idx) {
                arena:mem.Dynamic_Arena
                mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
                context.allocator=mem.dynamic_arena_allocator(&arena)
                reference:=Cleanup_Search{index=idx,first_state=s.first_state}
                other:=Cleanup_Origin_Query{facts=b.facts,allocator=context.allocator}
                if q!=nil { options.origins=&other }
                expected:=cleanup_flow(&reference,graph,seeds,options,limit,profile,owner)
                if !cleanup_stopping(idx) {
                    assert(local.limited==reference.limited && len(result)==len(expected))
                    for k,v in expected { assert(k in result && v==result[k]) }
                    if q!=nil {
                        assert(q.visited==other.visited && q.result.limited==other.result.limited)
                        assert(len(q.result.frames)==len(other.result.frames) && len(q.result.parents)==len(other.result.parents))
                        for k,v in other.result.frames { assert(k in q.result.frames && slice.equal(q.result.frames[k][:],v[:])) }
                        for k,v in other.result.parents { assert(k in q.result.parents && slice.equal(q.result.parents[k],v)) }
                    }
                }
            }
        }
        s.limited=s.limited || local.limited
        return result
    }
}
