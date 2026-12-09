package engine

import "core:mem"
import "core:slice"

// Only immutable parent lists are indexed. Each cache lives at most as
// long as its graphs. Store searches get a fresh cache after each scratch
// reset, even when a later query reuses the same temporary addresses.
Memory_Parent_Key :: struct { graph:^Cleanup_Origins, frame:int }
Memory_Trace_Cache :: struct {
    allocator:mem.Allocator,
    indexed:int,
    transitions:map[Memory_Parent_Key]map[int][]int,
    guards:map[[2]int]Cleanup_Predicate,
    paths:map[Memory_Call_Path]^Memory_Call_Path,
}

// Preserve the open-frame rule. All other transitions were already sorted
// unique sets. Construct each large row only once, indexed by actual call.
memory_parent_index :: proc(cache:^Memory_Trace_Cache,graph:^Cleanup_Origins,frame:int,parents:[]Cleanup_Caller)->map[int][]int {
    key:=Memory_Parent_Key{graph,frame}
    if table,ok:=cache.transitions[key]; ok { return table }
    if cache.indexed+len(parents)>250_000 { return nil }
    context.allocator=cache.allocator
    cache.indexed+=len(parents)
    // Most calls have only one parent. Pack their rows into one buffer
    // instead of allocating a dynamic array per call.
    table:=make(map[int][]int)
    counts:=make(map[int]int)
    for p in parents {
        if p.entry==0 { table[p.call]=MEMORY_OPEN_FRAME[:] }
        else { counts[p.call]+=1 }
    }
    when MEMORY_BENCH { bench_parent_edges+=len(parents) }
    if len(counts)>0 {
        reserve(&table,len(table)+len(counts))
        buffer:=make([]int,len(parents))
        for call,&n in counts {
            if call in table { n=0; continue } // an open parent subsumes all others
            table[call]=buffer[:n]
            buffer=buffer[n:]
        }
        for p in parents {
            n:=counts[p.call]
            if n==0 { continue }
            counts[p.call]=n-1
            table[p.call][n-1]=p.entry
        }
        when MEMORY_BENCH { bench_parent_edges+=len(parents) }
    }
    for _,&list in table {
        if len(list)==1 { continue }
        slice.sort(list)
        n:=1
        for x in list[1:] {
            if x!=list[n-1] { list[n]=x; n+=1 }
        }
        list=list[:n]
    }
    cache.transitions[key]=table
    return table
}

// Bindings and condition identities are fixed for a single overview.
// Avoid caching any query that can charge work or encounter saturation.
memory_trace_guard :: proc(cache:^Memory_Trace_Cache,idx:^Cleanup_Index,p:Cleanup_Predicate,call:int)->Cleanup_Predicate {
    c:=&idx.conditions
    key:=[2]int{call,int(p)}
    if c.work==nil && !c.limited {
        if v,ok:=cache.guards[key]; ok { return v }
    }
    memo:map[Cleanup_Predicate]Cleanup_Predicate
    v:=cleanup_bind_guard(c,idx.boolean_args,p,call,&memo)
    delete(memo)
    if c.work==nil && !c.limited && len(cache.guards)<32_768 {
        context.allocator=cache.allocator
        cache.guards[key]=v
    }
    return v
}

// Intern immutable suffixes only within the overview owning the retained
// nodes. The first witness and the outcome multiplicity stay unchanged.
memory_trace_path :: proc(cache:^Memory_Trace_Cache,call:int,outer:^Memory_Call_Path,retain:mem.Allocator)->^Memory_Call_Path {
    key:=Memory_Call_Path{call,outer}
    if path,ok:=cache.paths[key]; ok { return path }
    path:=new(Memory_Call_Path,retain); path^=key
    if len(cache.paths)<65_536 {
        context.allocator=cache.allocator
        cache.paths[key]=path
    }
    return path
}
