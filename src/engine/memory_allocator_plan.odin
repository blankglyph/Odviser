package engine

import "base:runtime"

// The three forward searches inspect the same rows with different target
// slices. Cache only immutable edge properties. Calls, frames, queue order,
// observations and budgets remain local to the original matched walk.
Memory_Allocator_Plan :: struct {
    offsets:[]u32, // high bit marks a shared source
    arcs:[]Memory_Allocator_Arc,
}
Memory_Allocator_Arc :: struct { target:u32, call:i32 }
ALLOCATOR_SHARED :: u32(1<<31)
ALLOCATOR_VALUE :: u32((1<<26)-1)
ALLOCATOR_SITE :: u32(1<<29)
ALLOCATOR_STRICT :: u32(1<<30)
ALLOCATOR_RESULT :: u32(1<<31)
#assert(int(max(Cleanup_Edge_Kind))<8)

memory_free_allocator_plan :: proc(p:^Memory_Allocator_Plan) {
    delete(p.offsets,runtime.heap_allocator())
    delete(p.arcs,runtime.heap_allocator())
    p^={}
}

memory_allocator_plan :: proc(inputs:^Memory_Search_Inputs,groups:int)->(plan:Memory_Allocator_Plan) {
    idx:=inputs.index
    // Amortize setup only on large repeated queries. Any unrepresentable
    // graph takes the direct path, with no change to analysis limits.
    when !#config(ODVISER_VERIFY_ALLOCATOR_PLAN,false) {
        if groups<8 || idx.next<50_000 || len(idx.allocations)<256 { return }
    }
    if idx.next>int(ALLOCATOR_VALUE) { return }
    bytes:=(idx.next+2)*size_of(u32)
    count:=0
    for value in 0..=idx.next {
        if value%4096==0 && cleanup_stopping(idx) { return }
        count+=len(cleanup_edges(idx.forward,value).arcs)
        if bytes+count*size_of(Memory_Allocator_Arc)>256<<20 { return }
    }
    plan.offsets=make([]u32,idx.next+2,runtime.heap_allocator())
    plan.arcs=make([]Memory_Allocator_Arc,count,runtime.heap_allocator())
    pos:=0
    for value in 0..=idx.next {
        if value%4096==0 && cleanup_stopping(idx) { memory_free_allocator_plan(&plan); return }
        plan.offsets[value]=u32(pos)
        if idx.shared[value] { plan.offsets[value]|=ALLOCATOR_SHARED }
        window:=cleanup_edges(idx.forward,value)
        for arc in window.arcs {
            edge:=cleanup_bound(window,arc)
            if edge.call < -int(max(i32)) || edge.call>int(max(i32)) { memory_free_allocator_plan(&plan); return }
            bits:=u32(edge.to) | u32(edge.kind)<<26
            if inputs.to_site[edge.to] { bits|=ALLOCATOR_SITE }
            if inputs.strict_relevant[edge.to] { bits|=ALLOCATOR_STRICT }
            if inputs.to_result[edge.to] { bits|=ALLOCATOR_RESULT }
            plan.arcs[pos]={bits,i32(edge.call)}
            pos+=1
        }
    }
    plan.offsets[idx.next+1]=u32(pos)
    return
}
