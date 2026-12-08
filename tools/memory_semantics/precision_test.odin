package memory_semantics

import "core:mem"
import "base:runtime"
import "core:testing"
import e "../../src/engine"
import f "../../tests/fixtures/memory_precision"

@test
storage_and_recursion :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a, "tests/fixtures/memory_precision")
    check_cases(t, &a, []Case{
        {"zero_capacity", "", ""},
        {"empty_nonzero", "", ""},
        {"empty_many", "", ""},
        {"zero_element", "", ""},
        {"zero_fixed", "", ""},
        {"positive", "Unreleased", "Unreleased"},
        {"unknown_length", "Unreleased", "Unreleased"},
        {"override", "", ""},
        {"first_append", "Released", ""},
        {"stored_allocator", "Temp", ""},
        {"select_descriptor", "Mixed", "Unreleased?"},
        {"reset_descriptor", "Released", ""},
        {"changed_context", "Released", ""},
        {"no_growth", "", ""},
        {"zero_depth", "Released", ""},
        {"depth_three", "Released", ""},
        {"opaque_depth", "Possibly_Released", ""},
        {"maybe_skip", "Possibly_Released", ""},
    })
    for alloc, i in a.idx.allocations {
        owner := name(&a, alloc.site)
        if owner=="select_descriptor" {
            heap, temp := false, false
            for x in a.o.allocations[i].outcomes {
                heap = heap || x.fate==.Unreleased
                temp = temp || x.fate==.Temp
            }
            testing.expect(t, heap && temp)
        }
        switch owner {
        case "first_append": check_site(t, &a, alloc.site, owner, "append(&a, 2)")
        case "stored_allocator": check_site(t, &a, alloc.site, owner, "append(&a, 4)")
        case "changed_context": check_site(t, &a, alloc.site, owner, "reserve(&a, 8)")
        case "zero_depth", "depth_three":
            proof := e.memory_evidence(&a.lookup, {.Outcome, i, 0})
            testing.expect(t, proof.stop == .Complete && proof.fate == .Released)
            witness(t, &a, proof.steps[:], []Event{{.Allocation, owner, "new(int)"}, {.Release, "retire", "free(ptr)"}})
            if owner=="depth_three" {
                witness(t,&a,proof.steps[:],[]Event{{.Argument,"retire","retire(ptr, count-1)"},{.Release,"retire","free(ptr)"}})
            }
        }
    }
}

@test
incomplete_evidence :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a, "tests/fixtures/memory_precision")
    // No indexed reset can be a false negative after truncated discovery.
    a.idx.reset_flow_limited = true
    reset := e.memory_reset_evidence(&a.idx, &a.o, {.Allocation, 0})
    testing.expect(t, reset.limited && len(reset.confirmed)==0 && len(reset.possible)==0)
    a.idx.reset_flow_limited = false
    a.idx.conditions.limited = true
    inventory := e.invalidation_index(&a.idx, &a.o)
    count := 0
    for event, i in inventory.events {
        if event.effective {
            count += 1
            testing.expect(t, e.memory_invalidation(&a.idx, &a.o, &inventory, i).limited)
        }
    }
    testing.expect(t, count>0)
    a.idx.conditions.limited = false
    stop := true
    a.idx.stop = &stop
    interrupted := e.memory_overview(&a.idx, &a.c)
    testing.expect(t, interrupted.limited)
    path := e.memory_evidence(&a.lookup, {.Outcome, 0, 0})
    testing.expect(t, path.stop==.Search_Limit && path.stop_reason!="")
}

@test
returned_value_limit :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c := e.build_catalog(e.absolute_path("tests/fixtures/memory_return_limit"), &e.Config{odin_root=ODIN_ROOT})
    idx := e.build_cleanup_index(&c)
    o := e.memory_overview(&idx, &c)
    testing.expect_value(t, len(o.allocations), 1)
    testing.expect(t, o.allocations[0].fate != .Released)

    // Count the result itself plus its incoming edges. At the boundary
    // the fallback must preserve a possible release without proving it.
    for width in 127..=128 {
        graph: e.Cleanup_Index
        graph.forward.allocator = context.allocator
        graph.backward.allocator = context.allocator
        b := e.Cleanup_Builder{index=&graph, scratch=context.allocator}
        b.procs[1] = {result=1}
        graph.call_targets[1] = make([dynamic]int, 1)
        graph.call_targets[1][0] = 1
        append(&graph.releases, {evidence=1, guard=e.GUARD_TRUE})
        for i in 0..<width { e.cleanup_link(&graph, i+2, 1) }
        e.cleanup_released_results(&b)
        testing.expect_value(t, e.memory_index_incomplete(&graph), width==128)
        testing.expect_value(t, graph.releases[0].guard, e.GUARD_UNKNOWN if width==128 else e.GUARD_TRUE)
    }
}

@test
storage_runtime :: proc(t: ^testing.T) {
    tracker: mem.Tracking_Allocator
    heap := runtime.heap_allocator()
    mem.tracking_allocator_init(&tracker, heap, heap)
    defer mem.tracking_allocator_destroy(&tracker)
    {
        context.allocator = mem.tracking_allocator(&tracker)
        f.zero_capacity()
        f.empty_nonzero()
        f.empty_many()
        f.zero_element()
        f.zero_fixed()
        f.override(context.allocator)
        f.no_growth()
        testing.expect(t, tracker.total_allocation_count == 0)
        f.changed_context()
        testing.expect(t, tracker.total_allocation_count == 1 && len(tracker.allocation_map) == 0)
    }
    observe(t, f.first_append, 0, 0)
    observe(t, f.zero_depth, 0, 0)
    observe(t, f.depth_three, 0, 0)
    observe(t, proc() { f.maybe_skip(true) }, 1, 0)
    observe(t, proc() { f.maybe_skip(false) }, 0, 0)
}
