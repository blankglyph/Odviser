package memory_semantics

import "core:mem"
import "core:testing"
import e "../../src/engine"

@test
retirement_and_borrowing :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a)
    resets, views := 0, 0
    for alloc, i in a.idx.allocations {
        owner := name(&a, alloc.site)
        if owner != "retired" && owner != "before_reset" && owner != "arena" && owner != "restore" { continue }
        resets += 1
        if !testing.expect_value(t, len(a.o.allocations[i].outcomes), 1) { continue }
        x := a.o.allocations[i].outcomes[0]
        if !testing.expect(t, x.allocator >= 0) { continue }
        kind := e.Memory_Allocator_Kind.Arena if owner == "arena" else e.Memory_Allocator_Kind.Temp
        testing.expect_value(t, a.o.allocators[x.allocator].kind, kind)
        proof := e.memory_evidence(&a.lookup, {.Outcome, i, 0})
        testing.expect_value(t, proof.lifetime, x.lifetime)
        if owner == "restore" {
            testing.expect(t, x.lifetime.state == .No_Match && x.lifetime.reset == 0)
            continue
        }
        if !testing.expectf(t, x.lifetime.state == .Traced && x.lifetime.reset > 0,
                            "%s missing reset: %v", owner, x.lifetime) { continue }
        ri := x.lifetime.reset - 1
        reset := a.idx.resets[ri]
        check_site(t, &a, reset.site, owner,
                   "mem.dynamic_arena_free_all(&pool)" if owner == "arena" else "free_all(context.temp_allocator)")
        findings := e.cleanup_findings(&a.idx, ri)
        testing.expect(t, !findings.limited)
        affected, later := false, false
        for item in findings.items {
            if item.kind == .Allocation && item.allocation == i { affected = true }
            if item.kind == .Later_Read {
                later = true
                testing.expect(t, name(&a, item.site) == owner && item.site.source.line > reset.site.source.line)
            }
        }
        testing.expectf(t, affected && later == (owner == "retired"), "%s affected=%v later=%v", owner, affected, later)
    }
    testing.expect_value(t, resets, 4)
    for b, i in a.o.borrows {
        owner := name(&a, b.use)
        if owner != "view_before" && owner != "view_after" { continue }
        views += 1
        check_site(t, &a, b.use, owner, "s[0]")
        testing.expect_value(t, b.state, e.Memory_Borrow_State.Released if owner == "view_after" else .Observed)
        testing.expect(t, !b.possible && !b.limited && b.allocation >= 0 &&
                       name(&a, a.idx.allocations[b.allocation].site) == owner)
        proof := e.memory_evidence(&a.lookup, {.Borrow, i, 0})
        testing.expect(t, proof.stop == .Complete && proof.allocation == b.allocation)
    }
    testing.expect_value(t, views, 2)
}

@test
effects_and_transfers :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a)
    calls: map[string]int
    for record in a.idx.indirect {
        site := a.idx.call_sites[record.call]
        owner := name(&a, site)
        if owner != "callback" && owner != "supplied" { continue }
        calls[owner] += 1
        check_site(t, &a, site, owner, "f(p)")
        targets := a.idx.call_targets[record.call]
        if owner == "callback" {
            testing.expect(t, record.reason == .Resolved && len(targets) == 1 && a.c.entries[targets[0]].name == "release")
        } else {
            testing.expect(t, record.reason == .Caller_Value && len(targets) == 0)
        }
    }
    testing.expect(t, calls["callback"] == 1 && calls["supplied"] == 1)

    ownership: map[string]e.Memory_Ownership_State
    for row, i in a.idx.ownership {
        owner := name(&a, row.site)
        if owner != "transfer" && owner != "loan" { continue }
        testing.expect(t, owner not_in ownership)
        ownership[owner] = row.state
        proof := e.memory_evidence(&a.lookup, {.Ownership, i, 0})
        testing.expect(t, proof.stop == .Complete && proof.ownership == i+1 && len(proof.steps) > 0)
    }
    testing.expect(t, len(ownership) == 2 && ownership["transfer"] == .Owned && ownership["loan"] == .Borrowed)
    launches: map[string]int
    for row, i in a.o.async_lifetimes {
        owner := name(&a, row.handoff)
        launches[owner] += 1
        check_site(t, &a, row.handoff, owner, "thread.create_and_start_with_data(p, worker)")
        testing.expect(t, row.target >= 0 && a.c.entries[row.target].name == "worker")
        testing.expect(t, row.allocation >= 0 && name(&a, a.idx.allocations[row.allocation].site) == owner)
        hazard := owner == "overlap"
        testing.expect_value(t, row.state, e.Memory_Async_State.Overlap if hazard else .Completed)
        testing.expect(t, !row.limited && row.possible == hazard)
        proof := e.memory_evidence(&a.lookup, {.Async, i, 0})
        testing.expect_value(t, proof.stop, e.Memory_Evidence_Stop.Async_Order if hazard else .Complete)
    }
    testing.expect(t, launches["overlap"] == 1 && launches["joined"] == 1 && len(launches) == 2)

    if !testing.expect_value(t, len(a.idx.handoffs), 1) { return }
    route := a.idx.handoffs[0]
    failed, sent, received, disposed := false, false, false, false
    for event in route.transitions {
        if event.kind == .Send && event.stage == .Sent { sent = true }
        if event.kind == .Receive && event.stage == .Received { received = true }
        if event.kind == .Release && event.stage == .Failed {
            check_site(t, &a, event.site, "send_packet", "delete(packet.data)")
            failed = true
        }
        if event.kind == .Release && event.stage == .Discard {
            check_site(t, &a, event.site, "receive_packet", "delete(packet.data)")
            disposed = true
        }
    }
    testing.expectf(t, sent && received && failed && disposed,
        "%s sent=%v received=%v sender cleanup=%v receiver cleanup=%v", route.channel, sent, received, failed, disposed)
}
