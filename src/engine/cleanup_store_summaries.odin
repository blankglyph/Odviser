package engine

import "core:mem"

// The preparation query must finish below the ordinary flow limit. Its
// closure contains every individual store query, so skipping the interior
// of an invocation cannot hide an individual query's work-limit diagnostic.
CLEANUP_STORE_PREPARE_LIMIT :: CLEANUP_FLOW_LIMIT / 4

// Within a matched invocation, the reachable facts depend only on its entry
// fact. Only its callers and the unmatched portion of the walk vary by store.
Cleanup_Store_Frame :: struct {
    children:[dynamic]Cleanup_Caller, // {callee entry fact, originating call}
    shared:[dynamic]int, allocations:[dynamic]int,
}
Cleanup_Store_Summaries :: struct {
    frames:map[int]Cleanup_Store_Frame,
    exits:map[[2]int][dynamic]int,
    ready:bool,
}

// Use exactly the origin facts, role filter, and remaining seeds of the
// individual backwards queries. An incomplete preparation is discarded.
cleanup_index_store_frames :: proc(s:^Cleanup_Search,owners:[]Memory_Owner,first_store:int,options:Cleanup_Flow_Options,
                                   summaries:^Cleanup_Store_Summaries,out:mem.Allocator) {
    seeds:[dynamic]int
    for &owner,i in owners {
        first:=first_store if i==0 else 0
        for si in owner.stores[first:] { memory_value_seeds(&seeds,s.index.stores[si].value) }
    }
    prepare:=options
    query:=Cleanup_Origin_Query{facts=options.origins.facts,allocator=out,prepare_stores=summaries}
    prepare.origins=&query
    probe:=Cleanup_Search{index=s.index,first_state=s.first_state}
    _=cleanup_flow(&probe,s.index.backward,seeds[:],prepare,CLEANUP_STORE_PREPARE_LIMIT)
}

cleanup_prepare_store_summaries :: proc(s:^Cleanup_Store_Summaries,f:^Cleanup_Flow_State,idx:^Cleanup_Index,q:^Cleanup_Origin_Query) {
    for state,i in f.work {
        if i%1024==0 && cleanup_stopping(idx) { return }
        frame,fact:=state[0],state[1]
        if frame==0 { continue }
        if allocation,ok:=q.facts[fact]; ok {
            _,info,_,_:=map_entry(&s.frames,frame); append(&info.allocations,allocation)
        }
        if idx.shared[cleanup_fact_value(fact)] {
            _,info,_,_:=map_entry(&s.frames,frame); append(&info.shared,fact)
        }
    }
    for target,callers in f.callers {
        if cleanup_stopping(idx) { return }
        for c in callers {
            if c.entry!=0 {
                _,info,_,_:=map_entry(&s.frames,c.entry); append(&info.children,{target,c.call})
            }
        }
    }
    for frame,returns in f.returns {
        if cleanup_stopping(idx) { return }
        for r in returns {
            _,list,_,_:=map_entry(&s.exits,[2]int{frame,r.call})
            append(list,r.target)
        }
    }
    s.ready=true
}
