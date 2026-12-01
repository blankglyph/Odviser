#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_descriptor_and_backing_lifetimes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_descriptors"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!overview.limited)

    // Each stale access must point to the operation that retired its storage.
    // The exact inventory also checks the safe clear, replacement and payload accesses.
    releases:=map[string]string{
        "read_backing saved[0]"="delete(buffer^)",
        "write_element buffer^[0]"="delete(buffer^)",
        "write_borrow cell^"="delete(buffer^)",
        "write_borrow raw[0]"="delete(buffer^)",
        "replace copy[0]"="delete(desc^)",
        "free_descriptor desc"="free(desc)",
        "field_alias old[0]"="delete(desc^)",
        "clear_field_pointer view[0]"="delete(h.ptr^)",
        "caller_clear saved[0]"="clear_alias(&a)",
        "caller_clear delete(saved)"="clear_alias(&a)",
        "caller_indirect_clear saved[0]"="fn(&a)",
        "caller_field_replace saved[0]"="renew(&h.values)",
        "caller_conditional_clear delete(a)"="clear_if(&a, flag)",
        "indirect_release a[0]"="fn(&a)",
        "conditional_release a[0]"="delete(a)",
        "field_of_element point.x"="delete(points)",
        "iterate_deleted a"="delete(a)",
        "choose_element selected^"="delete(a)",
        "defer_stale_access a[0]"="delete(a)",
    }
    for w in overview.warnings {
        name:=catalog.entries[w.site.entry].name
        if w.kind==.Unreleased { continue } // allocation fates checked below
        key:=fmt.tprintf("%s %s",name,w.site.text)
        want,listed:=releases[key]
        double_free:=key=="caller_clear delete(saved)" || name=="caller_conditional_clear"
        want_kind:=e.Memory_Warning_Kind.Double_Free if double_free else .Use_After_Free
        testing.expectf(t,listed && w.kind==want_kind,"Unexpected %v at %s",w.kind,key)
        testing.expectf(t,w.has_related && w.related.text==want,"%s traced to %s, expected %s",key,w.related.text,want)
        testing.expect_value(t,w.backing_access,!double_free && name!="free_descriptor")
        testing.expect_value(t,w.possible,name=="conditional_release" || name=="choose_element" || name=="caller_conditional_clear")
        if name=="choose_element" { testing.expect(t,w.site.guard==e.GUARD_TRUE) }
        delete_key(&releases,key)
    }
    testing.expectf(t,len(releases)==0,"Missing accesses: %v",releases)

    // These pairs each allocate the descriptor and backing independently and
    // release exactly one. The rest of the fixture cleans up both as applicable.
    paired,growths:=0,0
    for allocation,i in idx.allocations {
        name:=catalog.entries[allocation.site.entry].name
        want:=e.Memory_Fate.Released
        if name=="caller_clear" && allocation.site.text=="append(&a, 2)" { growths+=1 }
        if name=="release_descriptor_only" || name=="release_backing_only" {
            paired+=1
            is_descriptor:=allocation.site.text=="new([dynamic]int)"
            if is_descriptor==(name=="release_backing_only") { want=.Unreleased }
        }
        testing.expectf(t,overview.allocations[i].fate==want,"%s %s: expected %v, got %v",name,allocation.site.text,want,overview.allocations[i].fate)
    }
    testing.expect_value(t,paired,4)
    testing.expect_value(t,growths,1)
}
