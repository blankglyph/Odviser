package engine

// Deterministic extensions, independent of thread scheduling or transient
// free RAM. Never spend a query's witness allowance on another query.
CLEANUP_DECISIONS :: 100_000
CLEANUP_CONJUNCTIONS :: 500_000
Cleanup_Guard_Reserve :: struct { nodes,pairs:u8 }

// Above the original allowances charge a decision to its highest variable.
// Every use of that variable, including interprocedural substitutions, shares
// the same counters. Never split the interning tables or remap predicate IDs.
cleanup_guard_admit :: proc(c:^Cleanup_Conditions,root:int,pair:bool)->bool {
    if !c.partitioned || c.work!=nil { return false }
    if pair {
        if len(c.conjunctions)>=CLEANUP_CONJUNCTIONS+524_288 { return false }
    } else if len(c.nodes)>=CLEANUP_DECISIONS+262_144 { return false }
    if c.reserve==nil {
        // Admit the shared extension only for linear growth dominated by
        // independent inputs. Enlarging a combinatorial diagram also grows
        // downstream loop, container and ordering work. Keep its original
        // frontier. A canonical literal has one unique node per variable.
        literals:=0
        for n in c.nodes {
            if n.low==GUARD_TRUE && n.high==GUARD_FALSE { literals+=1 }
        }
        if literals<CLEANUP_DECISIONS/2 {
            c.partitioned=false
            return false
        }
        // A late decision may run with a temporary scratch allocator.
        c.reserve=make(map[int]Cleanup_Guard_Reserve,c.nodes.allocator)
    }
    _,usage,_,_:=map_entry(&c.reserve,root)
    if pair {
        if usage.pairs>=128 { return false }
        usage.pairs+=1
        bench_add(.condition_extra_pairs,1)
    } else {
        if usage.nodes>=32 { return false }
        usage.nodes+=1
        bench_add(.condition_extra_nodes,1)
    }
    return true
}

// The fixed point can add cross-component edges while running. Account for
// the linear part of discovery only once at pressure, without freezing or
// cutting the graph. Refund small rows (at most one value-layer set).
// Dense alias products never earn extra capacity by adding more objects.
CLEANUP_POINT_RESERVE :: 2_097_152
cleanup_point_reserve :: proc(idx:^Cleanup_Index,pts:map[int][dynamic]int)->int {
    credit,visited:=0,0
    for _,row in pts {
        if visited%4096==0 && cleanup_stopping(idx) { return 0 }
        visited+=1
        if len(row)<=CLEANUP_VALUE_LAYERS { credit+=len(row) }
        if credit>=CLEANUP_POINT_RESERVE { return CLEANUP_POINT_RESERVE }
    }
    return credit
}
