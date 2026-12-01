#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_effects_follow_call_declarations :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c := e.build_catalog(e.absolute_path("tests/fixtures/memory_declarations"), &e.Config{odin_root = ODIN_ROOT})
    idx := e.build_cleanup_index(&c)
    overview := e.memory_overview(&idx, &c)
    lookup := e.memory_evidence_index(&idx, &overview)
    testing.expect(t, !overview.limited)

    Expected :: struct { allocation, release: string }
    sites := map[string]Expected{
        "plain_drop"      = {"new(int)", ""},
        "qualified_drop"  = {"bi.new(int)", ""},
        "plain_free"      = {"new(int)", "free(p)"},
        "qualified_free"  = {"new(int)", "bi.free(p)"},
        "plain_array"     = {"reserve(&q, 12)", "delete(q)"},
        "qualified_array" = {"bi.reserve(&q, 12)", "bi.delete(q)"},
        "after_observe"   = {"new(int)", ""},
        "local_group"     = {"new(int)", ""},
        "shadowed_import" = {"new(int)", ""},
        "through_group"   = {"new(int)", "bi.free(p)"},
    }
    for alloc, i in idx.allocations {
        name := c.entries[alloc.site.entry].name
        want, exists := sites[name]
        if !testing.expectf(t, exists, "Unexpected allocation in %s", name) { continue }
        delete_key(&sites, name)
        testing.expect_value(t, alloc.site.text, want.allocation)
        row := overview.allocations[i]
        fate := e.Memory_Fate.Unreleased if want.release == "" else e.Memory_Fate.Released
        testing.expectf(t, row.fate == fate, "%s has fate %v, expected %v", name, row.fate, fate)
        if want.release != "" && testing.expect_value(t, len(row.outcomes), 1) {
            evidence := e.memory_evidence(&lookup, {.Outcome, i, 0})
            if testing.expect(t, len(evidence.steps) > 0) {
                last := evidence.steps[len(evidence.steps)-1]
                testing.expect_value(t, last.kind, e.Memory_Evidence_Kind.Release)
                testing.expect_value(t, last.site.text, want.release)
            }
        }
    }
    testing.expectf(t, len(sites) == 0, "Missing allocations %v", sites)

    leaks := map[string]bool{
        "plain_drop" = true, "qualified_drop" = true, "after_observe" = true,
        "local_group" = true, "shadowed_import" = true,
    }
    for warning in overview.warnings {
        name := c.entries[warning.site.entry].name
        testing.expectf(t, warning.kind == .Unreleased && leaks[name], "Unexpected %v in %s", warning.kind, name)
        if warning.kind == .Unreleased { delete_key(&leaks, name) }
    }
    testing.expectf(t, len(leaks) == 0, "Missing unreleased warnings %v", leaks)
    testing.expect_value(t, len(idx.resets), 1)
    if len(idx.resets) == 1 { testing.expect_value(t, idx.resets[0].site.text, "bi.free_all(context.temp_allocator)") }

    members := map[string]string{"after_observe" = "observe", "through_group" = "dispose"}
    for call, targets in idx.call_targets {
        caller := c.entries[idx.call_sites[call].entry].name
        if member, ok := members[caller]; ok {
            if testing.expect_value(t, len(targets), 1) { testing.expect_value(t, c.entries[targets[0]].name, member) }
            delete_key(&members, caller)
        }
    }
    testing.expectf(t, len(members) == 0, "Missing procedure group calls %v", members)
}
