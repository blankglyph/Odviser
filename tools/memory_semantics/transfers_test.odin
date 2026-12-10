package memory_semantics

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../../src/engine"

// Each relay returns its input unchanged. Recursive counts decrease to a
// base case and the sole callback is identity. Each factory invocation
// allocates afresh. Reading the second result does not release it.
@test
transfer_callers :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    // This fixture deliberately includes recursive borrow and field paths.
    // Check their incomplete status separately from the caller verdicts.
    a.c = e.build_catalog(e.absolute_path("tests/fixtures/memory_transfers"), &e.Config{odin_root=ODIN_ROOT})
    for d in a.c.diagnostics { testing.expectf(t, d.warning, "%s", d.message) }
    a.idx = e.build_cleanup_index(&a.c)
    a.o = e.memory_overview(&a.idx, &a.c)
    a.lookup = e.memory_evidence_index(&a.idx, &a.o)
    incomplete := 0
    for row in a.o.borrows { if row.limited { incomplete += 1 } }
    testing.expect(t, incomplete == 3 && a.o.order_limited == 2 && a.o.async_limited == 0)
    for row, i in a.o.allocations {
        owner := name(&a, a.idx.allocations[i].site)
        testing.expectf(t, row.order_limited == (owner == "make_c" || owner == "make_d"), "%s order", owner)
    }
    for owner, n in ([7]string{"make_d","make_e","make_f","make_g","make_h","make_generic","make_other"}) {
        seen: map[int]bool
        for alloc, i in a.idx.allocations {
            if name(&a, alloc.site) != owner { continue }
            check_site(t, &a, alloc.site, owner, "new(int)")
            for x, j in a.o.allocations[i].outcomes {
                if !testing.expectf(t, x.call != 0 && x.path != nil && x.path.call == x.call, "%s caller", owner) { continue }
                call := a.idx.call_sites[x.call]
                check_site(t, &a, call, "mixed", fmt.aprintf("%s()", owner))
                line := call.source.line
                testing.expectf(t, !seen[line], "%s repeated line %d", owner, line)
                seen[line] = true
                path := e.memory_evidence(&a.lookup, {.Outcome, i, j})
                testing.expect(t, path.call == x.call && path.allocation == i && path.allocator == x.allocator)
                testing.expect(t, x.allocator >= 0 && a.o.allocators[x.allocator].kind == .Context)
                if line == 48+n {
                    testing.expectf(t, x.fate == .Released && path.stop == .Complete, "%s: %v", owner, x.fate)
                    witness(t, &a, path.steps[:], []Event{
                        {.Allocation, owner, "new(int)"},
                        {.Release, "mixed", fmt.aprintf("free(%c)", 'd'+rune(n))},
                    })
                } else {
                    testing.expectf(t, line == 60+n && x.fate == .Unreleased && !x.limited, "%s: %v line %d", owner, x.fate, line)
                    if owner == "make_d" {
                        testing.expectf(t, path.stop == .Search_Limit && path.stop_reason != "", "recursive evidence %v %s", path.stop, path.stop_reason)
                    } else {
                        testing.expect(t, path.stop == .No_Release_Observed)
                    }
                    for step in path.steps { testing.expect(t, step.kind != .Release) }
                }
            }
        }
        testing.expectf(t, len(seen) == 2, "%s missing caller", owner)
    }
}
