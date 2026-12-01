#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_library_results_and_effective_individual_frees :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_individual/project"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    o:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!o.limited)
    expected:=map[string]e.Memory_Fate{
        "scanner_storage owned"=.Released,"scanner_storage lost"=.Unreleased,
        "dependency_storage original"=.Released,"dependency_storage copy"=.Unreleased,
        "dependency_storage buf"=.Released,"dependency_storage upper"=.Released,
        "dependency_storage items"=.Released,"dependency_storage raw"=.Released,"dependency_storage label"=.Temp,
        "buddy_example freed"=.Released,"buddy_example held"=.Arena,"buddy_double twice"=.Released,
        "arena_noop kept"=.Arena,"arena_noop other"=.Arena,"store_and_try h.data"=.Arena,
        "buddy_container items"=.Released,"arena_container items"=.Arena,
        "allocator_choice copy"=.Possibly_Released,
        "stack_order first"=.Possibly_Released,"stack_order _"=.Arena,
    }
    for allocation,i in idx.allocations {
        key:=fmt.tprintf("%s %s",catalog.entries[allocation.site.entry].name,allocation.site.label)
        want,ok:=expected[key]
        testing.expectf(t,ok && want==o.allocations[i].fate,"%s has fate %v (expected %v, listed %v)",key,o.allocations[i].fate,want,ok)
        delete_key(&expected,key)
    }
    testing.expectf(t,len(expected)==0,"Missing allocation sites: %v",expected)
    diagnostics:[dynamic]string
    for w in o.warnings { append(&diagnostics,fmt.tprintf("%v %s %s",w.kind,catalog.entries[w.site.entry].name,w.site.label)) }
    slice.sort(diagnostics[:])
    memory_overview_expect(t,diagnostics[:],{
        "Arena_Release arena_container items","Arena_Release arena_noop kept","Arena_Release arena_noop kept",
        "Arena_Release store_and_try h.data","Double_Free buddy_double twice","Possible_Release allocator_choice copy","Possible_Release release_int p","Possible_Release stack_order first",
        "Unreleased dependency_storage copy","Unreleased scanner_storage lost","Use_After_Free buddy_container items[0]","Use_After_Free buddy_example freed",
    })
    if reset:=memory_overview_reset(&catalog,&idx,"arena_noop"); testing.expect(t,reset>=0) {
        findings:=e.cleanup_findings(&idx,reset)
        memory_overview_expect(t,memory_overview_labels(&catalog,findings,.Allocation),{"kept","other"})
    }
    for p in o.procedures {
        switch catalog.entries[p.entry].name {
        case "arena_noop","arena_container","store_and_try": testing.expect_value(t,len(p.releases),0)
        case "buddy_example","buddy_container": testing.expect_value(t,len(p.releases),1)
        }
    }
    testing.expect_value(t,len(o.owners),1)
    for owner in o.owners {
        testing.expect_value(t,owner.status,e.Memory_Owner_Status.Arena)
        testing.expect_value(t,len(owner.releases),0)
    }
    for a in o.allocators {
        if a.kind!=.Arena || !a.has_site { continue }
        switch catalog.entries[a.site.entry].name {
        case "arena_noop","store_and_try","arena_container": testing.expect_value(t,len(a.releases),0)
        case "buddy_example","buddy_container": testing.expect(t,len(a.releases)>0)
        }
    }
}
