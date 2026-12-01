#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_indirect_resets_and_callback_contracts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_indirect"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!overview.limited)

    testing.expect_value(t,memory_overview_reset(&catalog,&idx,"heap_only"),-1)
    clear:=memory_overview_reset(&catalog,&idx,"clear_alloc")
    if testing.expect(t,clear>=0) {
        f:=e.cleanup_findings(&idx,clear)
        testing.expect(t,!f.limited)
        for kind in ([]e.Cleanup_Kind{.Allocation,.Caller_Binding,.Caller_Read}) {
            memory_overview_expect(t,memory_overview_labels(&catalog,f,kind),{"p"})
        }
        // clear(pool=allocator) already retired p. Only later survives to
        // the deferred destroy of that same arena.
        destroy:=memory_overview_reset(&catalog,&idx,"reset_via_pointer")
        if testing.expect(t,destroy>=0) {
            memory_overview_expect(t,memory_overview_labels(&catalog,e.cleanup_findings(&idx,destroy),.Allocation),{"later"})
        }
    }
    scoped:=memory_overview_reset(&catalog,&idx,"call_through_guard")
    if testing.expect(t,scoped>=0) {
        f:=e.cleanup_findings(&idx,scoped)
        testing.expect(t,!f.limited)
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.Allocation),{"left","right"})
    }
    async:=memory_overview_reset(&catalog,&idx,"known_registration")
    if testing.expect(t,async>=0) {
        memory_overview_expect(t,memory_overview_labels(&catalog,e.cleanup_findings(&idx,async),.Allocation),{})
    }
    // The dispatcher has three project targets across all callers. Only two
    // occur in the guard, even though the third uses the same indirect site.
    found:=false
    for record in idx.indirect {
        if catalog.entries[idx.call_sites[record.call].entry].name!="invoke" { continue }
        targets:[dynamic]string
        entries:=idx.call_targets[record.call]
        for entry in entries { append(&targets,catalog.entries[entry].name) }
        slice.sort(targets[:]); memory_overview_expect(t,targets[:],{"first","outside","second"})
        found=true
    }
    testing.expect(t,found)

    expected:=map[string]e.Memory_Fate{
        "unknown_registration cookie"=.Handed_Off, "unknown_registration unrelated"=.Handed_Off,
        "unknown_registration cookie.text"=.Handed_Off, "unknown_registration unrelated.text"=.Handed_Off,
        "known_registration cookie"=.Released, "known_registration unrelated"=.Handed_Off, "known_registration job"=.Released,
        "nested_unknown p"=.Handed_Off, "mixed_target p"=.Handed_Off,
    }
    for allocation,i in idx.allocations {
        key:=fmt.tprintf("%s %s",catalog.entries[allocation.site.entry].name,allocation.site.label)
        if want,ok:=expected[key]; ok {
            testing.expectf(t,overview.allocations[i].fate==want,"%s got %v, want %v",key,overview.allocations[i].fate,want)
            delete_key(&expected,key)
        }
    }
    testing.expect_value(t,len(expected),0)
    for release in idx.releases {
        procedure:=catalog.entries[release.site.entry].name
        testing.expectf(t,procedure!="unknown_registration" && procedure!="known_registration","Registration credited with a release: %s",release.site.text)
    }
}
