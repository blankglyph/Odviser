#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_overview_field_values_and_copies :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    catalog := e.build_catalog(e.absolute_path("tests/fixtures/memory_fields"), &e.Config{odin_root=ODIN_ROOT})
    index := e.build_cleanup_index(&catalog)
    overview := e.memory_overview(&index, &catalog)
    expected := map[string]e.Memory_Fate{
        `strings.clone("first receiver")` = .Released,
        `strings.clone("second receiver")` = .Stored,
        `strings.clone("overwritten")` = .Unreleased,
        `strings.clone("replacement")` = .Released,
        `strings.clone("original only")` = .Unreleased,
        `strings.clone("copy only")` = .Released,
        `strings.clone("returned copy")` = .Released,
        `strings.clone("left in source")` = .Unreleased,
        `strings.clone("shared before copy")` = .Released,
        `strings.clone("later source write")` = .Unreleased,
        `strings.clone("lost before destroy")` = .Unreleased,
        `strings.clone("seen by destroy")` = .Released,
        `strings.clone("original branch")` = .Released,
        `strings.clone("conditional branch")` = .Released,
        `strings.clone("shallow copy")` = .Released,
        `new_clone(1)` = .Released,
        `new_clone(2)` = .Unreleased,
        `strings.clone("original embedded field")` = .Released,
        `strings.clone("copy embedded field")` = .Unreleased,
        `strings.clone("lost on record assignment")` = .Unreleased,
        `strings.clone("read through existing address")` = .Released,
        `strings.clone("given to caller")` = .Handed_Off,
        `strings.clone("left temp",context.temp_allocator)` = .Temp,
        `strings.clone("right temp",context.temp_allocator)` = .Temp,
        // The empty descriptor acquires storage on the first append.
        `append(&result.lines,line)` = .Released,
        `strings.clone("appended value")` = .Released,
        `strings.clone("changed after append")` = .Unreleased,
    }
    testing.expect(t, !overview.limited)
    seen:=make(map[string]bool)
    for alloc, i in index.allocations {
        want, found := expected[alloc.site.text]
        testing.expectf(t, found && overview.allocations[i].fate == want, "%s got %v, want %v", alloc.site.text, overview.allocations[i].fate, want)
        seen[alloc.site.text]=true
    }
    testing.expect_value(t, len(seen), len(expected))
    double_frees: [dynamic]string
    for w in overview.warnings {
        if w.kind==.Double_Free { append(&double_frees,catalog.entries[w.site.entry].name) }
    }
    memory_overview_expect(t,double_frees[:],{"copy_then_free_twice"})
    reset:=memory_overview_reset(&catalog,&index,"reset_fields")
    if testing.expect(t,reset>=0) {
        findings:=e.cleanup_findings(&index,reset)
        memory_overview_expect(t,memory_overview_labels(&catalog,findings,.At_Reset),{"one.text","two.text"})
    }
}
