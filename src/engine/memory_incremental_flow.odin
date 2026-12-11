package engine

import "core:hash/xxhash"
import "core:mem"
import "core:slice"

// Admission limits only storage. Every declined or incomplete walk runs
// with its original full budget. Divide slots before scheduling workers.
MEMORY_SAVED_STATES :: 1<<20
Memory_Walk_Attempt :: struct {
    old:^Memory_Solved_Walk,
    row:Memory_Solved_Walk,
    limit:int,
    allocator:mem.Allocator,
    used,hit:bool,
}

memory_walk_attempts :: proc(inc:^Memory_Increment,tasks:[]Memory_Search_Task)->[][2]Memory_Walk_Attempt {
    if inc==nil || inc.remaining==0 || len(tasks)>32768 { return nil }
    rows:=make([][2]Memory_Walk_Attempt,len(tasks))
    limit:=min(131072,inc.remaining/max(1,len(tasks)*2))
    for &pair,i in rows {
        t:=tasks[i]
        for &a,j in pair {
            fields:=[3]int{int(t.query),t.owner,j}
            a.row.query=xxhash.XXH64(mem.slice_to_bytes(t.seeds),xxhash.XXH64(mem.ptr_to_bytes(&fields)))
            a.old=inc.prior[a.row.query]
            a.limit=limit
        }
    }
    return rows
}

// Worker arenas can disappear before publication. Copy admitted misses
// after joining, in task order. Hits already belong to the generation.
memory_walk_commit :: proc(inc:^Memory_Increment,attempts:[][2]Memory_Walk_Attempt) {
    if inc==nil { return }
    context.allocator=mem.dynamic_arena_allocator(&inc.arena)
    for &pair in attempts {
        for &a in pair {
            if !a.used { continue }
            inc.candidates+=1
            bench_add(.incremental_candidates,1)
            r:=a.row
            if a.hit {
                inc.hits+=1; inc.saved+=len(r.states)
                bench_add(.incremental_hits,1)
                bench_add(.incremental_states,len(r.states))
            }
            // Charge high-degree rows against the optional storage quota.
            // A declined record does not change any search budget.
            cost:=max(1+len(r.states)+len(r.parents),(len(r.dependencies)+15)/16)
            if len(r.states)==0 || cost>inc.remaining { continue }
            if !a.hit {
                r.dependencies=slice.clone(r.dependencies)
                r.states=slice.clone(r.states)
                r.parents=slice.clone(r.parents)
            }
            inc.remaining-=cost
            append(&inc.current.walks,r)
            bench_add(.incremental_saved,1)
        }
    }
}

memory_walk_filter :: #force_inline proc(o:Cleanup_Flow_Options,v:int)->int {
    bits:=0
    if o.relevant!=nil && !o.relevant[v] || o.partitions!=nil && o.partitions[v]&o.partition==0 { bits=1 }
    if o.roles!=nil { bits|=int(o.roles[v])<<1 }
    if o.covered!=nil { bits|=int(o.covered[v])<<9 }
    return bits
}

// A completed fixed point records the rows it actually expanded, including
// empty rows. Recheck the entire outgoing frontier, even edges that failed a
// filter. Any newly enabled path has a first changed seed or predecessor.
// Facts and observation masks are projections applied anew below.
memory_walk_dependencies :: proc(w:^Memory_Witness,idx:^Cleanup_Index,graph:Cleanup_Graph,seeds:[]int,o:Cleanup_Flow_Options,states:[][2]int)->bool {
    if o.origins!=nil && (o.origins.capture!=nil || o.origins.prepare_stores!=nil || o.origins.store_frames!=nil) { return false }
    if !memory_witness(w,int(o.backward),int(o.origins!=nil),int(o.roles!=nil),int(o.covered!=nil),int(o.allocates!=nil),len(seeds)) { return false }
    for seed in seeds {
        if !memory_witness(w,seed,memory_walk_filter(o,cleanup_fact_value(seed))) { return false }
    }
    inspected:=0
    for state,i in states {
        if i%1024==0 && cleanup_stopping(idx) { return false }
        value:=cleanup_fact_value(state[1])
        if value<=0 || value>idx.next || state[0]<0 || cleanup_fact_value(state[0])>idx.next { return false }
        edges:=cleanup_edges(graph,value)
        targets:=o.allocates[value]
        inspected+=len(edges.arcs)+len(targets)
        if inspected>MEMORY_SAVED_STATES { return false }
        if !memory_witness(w,value,int(idx.shared[value]),len(edges.arcs),len(targets)) ||
           !memory_witness(w,..targets[:]) { return false }
        for arc in edges.arcs {
            edge:=cleanup_bound(edges,arc)
            if !memory_witness(w,edge.to,edge.call,int(edge.kind),memory_walk_filter(o,edge.to)) { return false }
        }
    }
    return !w.checking || w.at==len(w.prior)
}

memory_walk_restore :: proc(a:^Memory_Walk_Attempt,idx:^Cleanup_Index,graph:Cleanup_Graph,seeds:[]int,o:Cleanup_Flow_Options)->(Cleanup_Reached,bool) {
    a.used=true
    a.allocator=context.allocator
    r:=a.old
    if r==nil || len(r.states)==0 || len(r.states)>CLEANUP_FLOW_LIMIT { return nil,false }
    w:=Memory_Witness{checking=true,prior=r.dependencies}
    if !memory_walk_dependencies(&w,idx,graph,seeds,o,r.states) { return nil,false }
    a.hit=true; a.row=r^
    if q:=o.origins; q!=nil {
        f:=Cleanup_Flow_State{}
        f.work=slice.clone_to_dynamic(r.states)
        for p in r.parents {
            _,list,_,_:=map_entry(&f.callers,p[0])
            append(list,Cleanup_Caller{p[1],p[2]})
        }
        q.visited=len(f.work)
        cleanup_collect_origins(&f,q)
        return nil,true
    }
    reached:=make(Cleanup_Reached)
    for state in r.states {
        fact:=state[1]
        if o.observations!=nil && !o.observations[cleanup_fact_value(fact)] { continue }
        hits:=reached[fact]; hits+={.Reached}
        if state[0]==0 { hits+={.Unmatched} }
        reached[fact]=hits
    }
    return reached,true
}

memory_walk_capture :: proc(a:^Memory_Walk_Attempt,idx:^Cleanup_Index,graph:Cleanup_Graph,seeds:[]int,o:Cleanup_Flow_Options,f:^Cleanup_Flow_State) {
    if len(f.work)==0 || len(f.work)>=a.limit { return }
    count:=0
    if o.origins!=nil {
        for _,list in f.callers {
            count+=len(list)
            if len(f.work)+count>=a.limit { return }
        }
    }
    // Bound optional storage proportionally to each saved state. A
    // large frontier simply continues through the ordinary full walk.
    w:=Memory_Witness{limit=min(16*a.limit,512+16*(1+len(f.work)+count))}
    if !memory_walk_dependencies(&w,idx,graph,seeds,o,f.work[:]) { return }
    a.row.dependencies=slice.clone(w.words[:],a.allocator)
    a.row.states=slice.clone(f.work[:],a.allocator)
    if count>0 {
        a.row.parents=make([][3]int,count,a.allocator)
        i:=0
        for target,list in f.callers {
            for caller in list {
                a.row.parents[i]={target,caller.entry,caller.call}
                i+=1
            }
        }
    }
}
