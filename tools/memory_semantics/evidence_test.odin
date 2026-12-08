package memory_semantics

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../../src/engine"

// Require these source events in order, allowing explanatory nodes between them.
Event :: struct { kind: e.Memory_Evidence_Kind, owner, text: string }
witness :: proc(t: ^testing.T, a: ^Analysis, steps: []e.Memory_Evidence_Step, want: []Event) {
    at := 0
    for step in steps {
        if at == len(want) { break }
        event := want[at]
        if step.kind != event.kind || name(a, step.site) != event.owner || step.site.text != event.text { continue }
        check_site(t, a, step.site, event.owner, event.text)
        at += 1
    }
    if at < len(want) {
        testing.expectf(t, false, "Missing event %v after %d matches", want[at], at)
        for step in steps { fmt.println(step.kind, name(a, step.site), step.site.text) }
    }
}

@test
callers_and_hazards :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a)
    graph := e.memory_scope_graph(&a.idx)
    factories, hazards := 0, 0
    for alloc, i in a.idx.allocations {
        owner := name(&a, alloc.site)
        if owner == "maybe" {
            yes := e.memory_evidence(&a.lookup, {.Outcome, i, 0})
            no := e.memory_evidence(&a.lookup, {.Other_Branch, i, 0})
            testing.expect(t, yes.stop == .Complete && .Conditional in yes.release_reasons)
            testing.expect(t, yes.branch.taken && !no.branch.taken && yes.branch.site.source == no.branch.site.source)
            testing.expect(t, no.fate == .Unreleased && no.stop == .No_Release_Observed)
            witness(t, &a, yes.steps[:], []Event{{.Allocation, owner, "new(int)"}, {.Release, owner, "free(p)"}})
            for step in no.steps { testing.expect(t, step.kind != .Release) }
        }
        if owner == "store" {
            proof := e.memory_evidence(&a.lookup, {.Outcome, i, 0})
            witness(t, &a, proof.steps[:], []Event{{.Allocation, owner, "new(int)"}, {.Field_Store, owner, "pending = new(int)"}})
        }
        if owner != "factory" && owner != "generic" { continue }
        factories += 1
        good := "keep" if owner == "factory" else "generic_keep"
        bad := "discard" if owner == "factory" else "generic_drop"
        observed: map[string]bool
        for x, j in a.o.allocations[i].outcomes {
            if !testing.expect(t, x.call != 0 && x.path != nil && x.path.call == x.call) { continue }
            call := a.idx.call_sites[x.call]
            caller := name(&a, call)
            testing.expect(t, !observed[caller])
            observed[caller] = true
            arg := "factory()" if owner == "factory" else ("generic(int)" if caller == good else "generic(f32)")
            check_site(t, &a, call, caller, arg)
            path := e.memory_evidence(&a.lookup, {.Outcome, i, j})
            testing.expect(t, path.allocation == i && x.allocator >= 0 && path.allocator == x.allocator)
            testing.expect(t, path.call == x.call && a.o.allocators[x.allocator].kind == .Context)
            if caller == good {
                testing.expect(t, x.fate == .Released && path.stop == .Complete)
                witness(t, &a, path.steps[:], []Event{
                    {.Allocation, owner, "new(int)" if owner == "factory" else "new(T)"},
                    {.Release, good, "free(factory())" if owner == "factory" else "free(generic(int))"},
                })
            } else {
                testing.expect(t, caller == bad && x.fate == .Unreleased && path.stop == .No_Release_Observed)
                count := 0
                for w in a.o.warnings {
                    if w.kind == .Unreleased && w.allocation == i {
                        testing.expect(t, w.site.source == call.source && w.related.source == alloc.site.source && w.outcome == j)
                        count += 1
                    }
                }
                testing.expect_value(t, count, 1)
            }
            // Entry scopes must not import the sibling caller's disposition.
            reach := e.memory_reach(&a.idx, &a.c, &graph, {kind=.Entry, entry=call.entry})
            for other in a.o.allocations[i].outcomes {
                testing.expect_value(t, e.memory_scope_outcome(&reach, &a.idx, alloc.site.entry, other), other.call == x.call)
            }
        }
        testing.expect(t, len(observed) == 2 && observed[good] && observed[bad])
    }
    testing.expect_value(t, factories, 2)
    for w, i in a.o.warnings {
        if name(&a, w.site) != "nested" || w.kind != .Use_After_Free { continue }
        hazards += 1
        // The local warning anchors the pointer and the call that retires it.
        // The expanded proof must additionally reach the actual callee free.
        check_site(t, &a, w.site, "nested", "p")
        testing.expect(t, a.c.entries[w.site.entry].file.src[w.site.source.end_offset] == '^')
        check_site(t, &a, w.related, "nested", "forward(p)")
        path := e.memory_evidence(&a.lookup, {.Warning, i, 0})
        testing.expect(t, path.stop == .Complete && !path.possible && path.allocation >= 0 &&
                       name(&a, a.idx.allocations[path.allocation].site) == "nested")
        witness(t, &a, path.steps[:], []Event{
            {.Allocation, "nested", "new(int)"}, {.Argument, "nested", "forward(p)"},
            {.Argument, "forward", "release(p)"}, {.Release, "release", "free(p)"}, {.Use, "nested", "p"},
        })
        // Restrict only this diagnostic query. Absence under a budget is not safety.
        short := e.memory_evidence(&a.lookup, {.Warning, i, 0}, limit=2, total_limit=2)
        testing.expect(t, short.stop == .Search_Limit && short.work <= 2 && len(short.steps) < len(path.steps))
    }
    testing.expect_value(t, hazards, 1)
    partial := e.memory_overview(&a.idx, &a.c, order_budget=1)
    testing.expect(t, partial.order_limited > 0)
    for alloc, i in a.idx.allocations {
        if name(&a, alloc.site) == "nested" { testing.expect(t, partial.allocations[i].order_limited) }
    }
}

@test
foreign_contracts :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a, FOREIGN)
    check_cases(t, &a, []Case{
        {"unknown", "Handed_Off", ""},
        {"paired", "Released", ""},
    })
    seen: bit_set[e.Memory_Boundary_Kind]
    for b in a.idx.boundaries {
        seen += {b.kind}
        #partial switch b.kind {
        case .Allocation: check_site(t, &a, b.site, "paired", "SDL_malloc(32)")
        case .Release: check_site(t, &a, b.site, "paired", "SDL_free(p)")
        case .Unknown: check_site(t, &a, b.site, "unknown", "opaque(p)")
        }
    }
    testing.expect(t, seen == {.Allocation, .Release, .Unknown} && len(a.idx.boundaries) == 3)
    for alloc, i in a.idx.allocations {
        path := e.memory_evidence(&a.lookup, {.Outcome, i, 0})
        if name(&a, alloc.site) == "unknown" {
            testing.expect_value(t, path.stop, e.Memory_Evidence_Stop.Opaque_Call)
            witness(t, &a, path.steps[:], []Event{{.Allocation, "unknown", "new(int)"}, {.Opaque_Call, "unknown", "opaque(p)"}})
        } else {
            testing.expect_value(t, path.stop, e.Memory_Evidence_Stop.Complete)
            witness(t, &a, path.steps[:], []Event{{.Allocation, "paired", "SDL_malloc(32)"}, {.Release, "paired", "SDL_free(p)"}})
        }
    }
}
