package memory_semantics

import "core:mem"
import "core:testing"
import "core:strings"
import e "../../src/engine"

// A tracking allocator forwards through each ledger. The backing allocator
// is still reachable after 32 wrappers, and a cycle cannot reach an outsider.
@test
long_allocator_dependencies :: proc(t:^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    idx: e.Cleanup_Index
    o: e.Memory_Overview
    for i in 0..<41 {
        append(&o.allocators, e.Memory_Allocator{backing_allocator=i+1})
        if i == 0 { continue }
        wrapper := new(e.Allocator_Interface)
        wrapper.kind = .Tracking
        append(&wrapper.parents, i+1)
        idx.interfaces[i] = wrapper
    }
    append(&o.allocators, e.Memory_Allocator{backing_allocator= -1})
    idx.allocator_factories[41] = "core:mem.arena_allocator"
    testing.expect(t, e.allocator_chain_contains(&o, 1, 41))
    testing.expect(t, e.allocator_growth_retains_bytes(&idx, 1, .Resize))
    o.allocators[40].backing_allocator = 1
    idx.interfaces[40].parents[0] = 1
    testing.expect(t, !e.allocator_chain_contains(&o, 1, 41))
    testing.expect(t, !e.allocator_growth_retains_bytes(&idx, 1, .Resize))
}

// Saturating one variable must not destroy the identity of a later
// procedure's independent predicate or make an unknown test true.
@test
independent_guard_capacity :: proc(t:^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    idx: e.Cleanup_Index
    c := &idx.conditions
    c.partitioned = true
    for i in 1..=e.CLEANUP_DECISIONS {
        _ = e.cleanup_decision(c, i, e.GUARD_FALSE, e.GUARD_TRUE)
    }
    a := e.cleanup_decision(c, 100_001, e.GUARD_FALSE, e.GUARD_TRUE)
    b := e.cleanup_decision(c, 100_002, e.GUARD_FALSE, e.GUARD_TRUE)
    both := e.cleanup_and(c, a, b)
    testing.expect(t, !c.limited && abs(both)>1 && a!=b)
    testing.expect_value(t, e.cleanup_and(c, both, -b), e.GUARD_FALSE)
    testing.expect_value(t, e.cleanup_or(c, both, e.cleanup_and(c,a,-b)), a)
    for i in 2..<34 {
        testing.expect(t, e.cleanup_decision(c, 200_000, e.Cleanup_Predicate(i), e.GUARD_TRUE)!=e.GUARD_UNKNOWN)
    }
    testing.expect(t, !c.limited)
    exhausted := e.cleanup_decision(c, 200_000, 34, e.GUARD_TRUE)
    testing.expect(t, exhausted==e.GUARD_UNKNOWN && e.memory_index_incomplete(&idx))
    later := e.cleanup_decision(c, 300_000, e.GUARD_FALSE, e.GUARD_TRUE)
    testing.expect(t, abs(later)>1 && later!=a && later!=b)
    testing.expect_value(t, e.cleanup_and(c, later, -later), e.GUARD_FALSE)
    testing.expect_value(t, e.cleanup_and(c, later, exhausted)==e.GUARD_TRUE, false)
    testing.expect_value(t, e.cleanup_and(c, a, b), both)
}

// The optional large source is generated outside normal discovery by
// tools/memory_bench/check_guards.py. The two arms are complementary.
GUARD_PROJECT :: #config(ODVISER_TEST_GUARD_PROJECT,"")
when GUARD_PROJECT!="" {
    @test
    isolated_cleanup_paths :: proc(t:^testing.T) {
        arena: mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena)
        defer mem.dynamic_arena_destroy(&arena)
        context.allocator = mem.dynamic_arena_allocator(&arena)
        a: Analysis
        analyze(t, &a, GUARD_PROJECT)
        testing.expect_value(t, len(a.idx.allocations), 16_600)
        testing.expect(t, len(a.idx.conditions.nodes)>e.CLEANUP_DECISIONS)
        possible, wrong := 0, 0
        for alloc, i in a.idx.allocations {
            owner := name(&a, alloc.site)
            row := a.o.allocations[i]
            if strings.has_suffix(owner, "_165") {
                possible += 1
                if row.fate != .Possibly_Released { wrong += 1 }
                yes := e.memory_evidence(&a.lookup, {.Outcome, i, 0})
                no := e.memory_evidence(&a.lookup, {.Other_Branch, i, 0})
                testing.expect(t, yes.stop == .Complete && no.stop == .No_Release_Observed)
                witness(t, &a, yes.steps[:], []Event{{.Allocation, owner, "new(int)"}, {.Release, owner, "free(p)"}})
                for step in no.steps { testing.expect(t, step.kind != .Release) }
            } else if row.fate != .Released { wrong += 1 }
        }
        testing.expect_value(t, possible, 100)
        testing.expect_value(t, wrong, 0)
    }
}

@test
handoff_alias_chain :: proc(t:^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c := e.build_catalog(e.absolute_path("tests/fixtures/memory_alias_budget"), &e.Config{odin_root=ODIN_ROOT})
    b := e.Cleanup_Builder{catalog=&c}
    s := e.Handoff_Search{b=&b}
    found := false
    for entry, i in c.entries {
        if entry.name!="long_alias" { continue }
        body := e.handoff_body(&s,i)
        if !testing.expect_value(t, len(body.calls), 2) { return }
        for call, j in body.calls {
            value := e.memory_argument(call.args[0])
            testing.expect_value(t, e.handoff_matches(body,value,"original",nil,call), j==0)
            testing.expect_value(t, e.handoff_matches(body,value,"other",nil,call), j==1)
        }
        found = true
    }
    testing.expect(t, found)
}

@test
partition_reserve_accounting :: proc(t:^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c := e.Cleanup_Conditions{partitioned=true}
    // Two inputs plus many compound nodes must not enable the extension.
    a := e.cleanup_decision(&c, 1, e.GUARD_FALSE, e.GUARD_TRUE)
    b := e.cleanup_decision(&c, 2, e.GUARD_FALSE, e.GUARD_TRUE)
    for i in 3..=e.CLEANUP_DECISIONS {
        _ = e.cleanup_decision(&c, i, a, b)
    }
    testing.expect_value(t,e.cleanup_decision(&c,100_001,a,b),e.GUARD_UNKNOWN)
    testing.expect(t,c.limited && !c.partitioned && len(c.reserve)==0)
    // Test the per-root counters on an admitted table.
    c = {partitioned=true}
    for i in 1..=e.CLEANUP_DECISIONS {
        _ = e.cleanup_decision(&c, i, e.GUARD_FALSE, e.GUARD_TRUE)
    }
    for _ in 0..<128 { testing.expect(t,e.cleanup_guard_admit(&c,17,true)) }
    testing.expect(t,!e.cleanup_guard_admit(&c,17,true))
    testing.expect(t,e.cleanup_guard_admit(&c,18,true))
    testing.expect(t,e.cleanup_guard_admit(&c,17,false))
    used := 0
    c.work = &used
    testing.expect(t,!e.cleanup_guard_admit(&c,19,false) && !e.cleanup_guard_admit(&c,19,true))

    idx: e.Cleanup_Index
    sparse := make([dynamic]int,e.CLEANUP_VALUE_LAYERS)
    dense := make([dynamic]int,e.CLEANUP_VALUE_LAYERS+1)
    rows: map[int][dynamic]int
    rows[0] = dense
    rows[1] = sparse
    testing.expect_value(t,e.cleanup_point_reserve(&idx,rows),len(sparse))
    for i in 2..=1+e.CLEANUP_POINT_RESERVE/len(sparse) { rows[i] = sparse }
    testing.expect_value(t,e.cleanup_point_reserve(&idx,rows),e.CLEANUP_POINT_RESERVE)
    stopped := true
    idx.stop = &stopped
    testing.expect_value(t,e.cleanup_point_reserve(&idx,rows),0)
}
