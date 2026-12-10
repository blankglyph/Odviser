package engine

import "core:mem"

// A shared slot resets the caller stack in both directions. Trace it
// backward once for its origins, and forward to prove which stores can
// reach that exact slot and role in reverse. Each such store still runs
// its own search for all paths outside the cached open facts.
Cleanup_Common_Origins :: struct {
    covered:[]u16,
    stores:Cleanup_Reached,
    origins:Cleanup_Origins,
}

cleanup_common_applies :: proc(c:^Cleanup_Common_Origins,seeds:[]int) -> bool {
    if c==nil || c.covered==nil { return false }
    for seed in seeds { if .Reached in c.stores[seed] { return true } }
    return false
}

// Pick the busiest shared slot observed by a costly direct search. The
// choice affects only reuse. A miss always leaves the direct query intact.
cleanup_shared_store_seed :: proc(idx:^Cleanup_Index,bits:[]u16) -> int {
    best,degree:=0,0
    for id in idx.shared {
        if bits[id]&0xfe==0 { continue }
        n:=len(cleanup_edges(idx.backward,id).arcs)
        if n>degree || n==degree && id<best { best=id; degree=n }
    }
    if degree<2 { return 0 }
    layer:=1
    for bits[best] & (1<<uint(layer))==0 { layer+=1 }
    return cleanup_fact(best,layer)
}

cleanup_common_origins :: proc(s:^Cleanup_Search,options:Cleanup_Flow_Options,fact:int,owners:[]Memory_Owner,first:int,out:mem.Allocator) -> Cleanup_Common_Origins {
    if fact==0 || !s.index.shared[cleanup_fact_value(fact)] { return {} }
    idx:=s.index
    seed:=[]int{fact}
    context.allocator=out
    common:=Cleanup_Common_Origins{covered=make([]u16,idx.next+1,out)}
    probe:=Cleanup_Search{index=idx,first_state=s.first_state}
    q:=Cleanup_Origin_Query{facts=options.origins.facts,allocator=out,capture=common.covered}
    _=cleanup_flow(&probe,idx.backward,seed,{backward=true,roles=options.roles,origins=&q})
    if probe.limited || cleanup_stopping(idx) { return {} }
    common.origins=q.result
    observed:=make([]bool,idx.next+1)
    for &owner,i in owners { for si in owner.stores[first if i==0 else 0:] { observed[idx.stores[si].value]=true } }
    common.stores=cleanup_flow(&probe,idx.forward,seed,{roles=options.roles,observations=observed})
    if probe.limited || cleanup_stopping(idx) { return {} }
    return common
}

// Neither result owns the other’s buffers. Combine overlapping entries in
// per-store scratch and borrow the remaining immutable lists.
cleanup_merge_origins :: proc(dst,src:^Cleanup_Origins) {
    for k,frames in src.frames {
        local,ok:=dst.frames[k]
        if !ok { dst.frames[k]=frames; continue }
        both:[dynamic]int
        append(&both,..local[:])
        for frame in frames { memory_append_unique(&both,frame) }
        dst.frames[k]=both
    }
    for k,parents in src.parents {
        local,ok:=dst.parents[k]
        if !ok { dst.parents[k]=parents; continue }
        both:=make([]Cleanup_Caller,len(local)+len(parents))
        copy(both,local); copy(both[len(local):],parents)
        dst.parents[k]=both
    }
}
