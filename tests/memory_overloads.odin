#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_overloads_select_members_and_preserve_alternatives :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c := e.build_catalog(e.absolute_path("tests/fixtures/memory_overloads"), &e.Config{odin_root = ODIN_ROOT})
    idx := e.build_cleanup_index(&c)
    overview := e.memory_overview(&idx, &c)
    evidence := e.memory_evidence_index(&idx, &overview)
    testing.expect(t, !overview.limited)

    targets := map[string][]string{
        "direct" = {"alloc_wide"}, "grouped" = {"alloc_wide"},
        "released" = {"discard"}, "observed" = {"observe"}, "generic_visit" = {"discard", "observe"},
        "local_group" = {"discard"}, "local_alias" = {"observe"}, "local_type" = {"observe"}, "nested_locals" = {"discard"},
    }
    for call, members in idx.call_targets {
        caller := c.entries[idx.call_sites[call].entry].name
        expected, ok := targets[caller]
        if !ok { continue }
        got: [dynamic]string
        for member in members { append(&got, c.entries[member].name) }
        slice.sort(got[:])
        testing.expectf(t, slice.equal(got[:], expected), "%s calls %v, expected %v", caller, got, expected)
        delete_key(&targets, caller)
    }
    testing.expectf(t, len(targets) == 0, "Missing calls %v", targets)

    callers := map[string]bool{"direct" = true, "grouped" = true}
    fates := map[string]e.Memory_Fate{
        "released" = .Released, "observed" = .Unreleased, "generic_visit" = .Possibly_Released,
        "local_group" = .Released, "local_alias" = .Unreleased, "local_type" = .Unreleased, "nested_locals" = .Released,
    }
    for allocation, i in idx.allocations {
        owner := c.entries[allocation.site.entry].name
        row := overview.allocations[i]
        if owner == "alloc_wide" {
            testing.expect_value(t, row.fate, .Released)
            for outcome, j in row.outcomes {
                caller := c.entries[e.memory_outcome_site(&idx, i, outcome).entry].name
                testing.expect(t, callers[caller])
                delete_key(&callers, caller)
                path := e.memory_evidence(&evidence, {.Outcome, i, j})
                if testing.expect(t, len(path.steps) > 0) {
                    last := path.steps[len(path.steps)-1]
                    testing.expect_value(t, last.kind, .Release)
                    testing.expect_value(t, c.entries[last.site.entry].name, caller)
                    testing.expect_value(t, last.site.text, "free(p)")
                }
            }
        } else if fate, ok := fates[owner]; ok {
            testing.expectf(t, row.fate == fate, "%s fate %v, expected %v", owner, row.fate, fate)
            delete_key(&fates, owner)
            if owner == "generic_visit" {
                if testing.expect_value(t, len(row.outcomes), 1) { testing.expect_value(t, row.outcomes[0].fate, .Possibly_Released) }
            }
            if owner == "released" && testing.expect_value(t, len(row.outcomes), 1) {
                path := e.memory_evidence(&evidence, {.Outcome, i, 0})
                if testing.expect(t, len(path.steps) > 0) {
                    last := path.steps[len(path.steps)-1]
                    testing.expect_value(t, last.kind, .Release)
                    testing.expect_value(t, c.entries[last.site.entry].name, "discard")
                }
            }
        }
    }
    testing.expectf(t, len(callers) == 0 && len(fates) == 0, "Missing outcomes %v %v", callers, fates)
    leak, possible_read := false, false
    for w in overview.warnings {
        caller := c.entries[w.site.entry].name
        if caller == "observed" { testing.expect_value(t, w.kind, .Unreleased); leak = true }
        if caller == "generic_visit" && w.kind == .Use_After_Free {
            testing.expect(t, w.possible)
            possible_read = true
        }
    }
    testing.expect(t, leak)
    testing.expect(t, possible_read)

    // The installed queue exports push_back and variadic push_back_elems as push.
    // Check the actual dependency declaration attached to this call.
    queue_members := map[string]string{"queue_one" = "push_back", "queue_many" = "push_back_elems", "queue_slice" = "push_back_elems"}
    for boundary in idx.boundaries {
        caller := c.entries[boundary.site.entry].name
        member, ok := queue_members[caller]
        if !ok { continue }
        for decl in c.entries {
            if decl.source == boundary.source && decl.name == member { delete_key(&queue_members, caller) }
        }
    }
    testing.expectf(t, len(queue_members) == 0, "Missing queue.push declarations %v", queue_members)
}
