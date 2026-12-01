#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_overview_owner_and_map_release_evidence :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    catalog := e.build_catalog(e.absolute_path("tests/fixtures/memory_owners_maps"), &e.Config{odin_root=ODIN_ROOT})
    idx := e.build_cleanup_index(&catalog)
    o := e.memory_overview(&idx, &catalog)
    testing.expect(t, !o.limited)

    // Inspect the actual allocation expression. On first insertion, the key,
    // value and implicit backing allocation all have the same source line.
    clones := map[string]e.Memory_Fate{
        `strings.clone("retained")` = .Stored,
        `strings.clone("unrelated")` = .Released,
        `strings.clone("released via alias")` = .Released,
        `strings.clone("one released")` = .Released,
        `strings.clone("one retained")` = .Stored,
        `strings.clone("returned member")` = .Released,
        `strings.clone("held key")` = .Released,
        `strings.clone("held value")` = .Stored,
        `strings.clone("key only")` = .Released,
        `strings.clone("value retained")` = .Unreleased,
        `strings.clone("zero key one")` = .Unreleased,
        `strings.clone("zero key two")` = .Unreleased,
        `strings.clone("zero value one")` = .Released,
        `strings.clone("zero value two")` = .Released,
        `strings.clone("literal key")` = .Unreleased,
        `strings.clone("literal value")` = .Unreleased,
        `strings.clone("returned key")` = .Unreleased,
        `strings.clone("returned value")` = .Released,
        `strings.clone("key member")` = .Released,
        `strings.clone("value member")` = .Unreleased,
        `strings.clone("removed key")` = .Unreleased,
        `strings.clone("removed value")` = .Released,
        `strings.clone("named key")` = .Released,
        `strings.clone("named value")` = .Unreleased,
        `strings.clone("inner key")` = .Released,
        `strings.clone("inner value")` = .Unreleased,
        `strings.clone("outer key")` = .Unreleased,
    }
    others := map[string]e.Memory_Fate{
        "keys_only m" = .Unreleased,
        "values_only m" = .Released,
        "backing_only m" = .Released,
        "return_map m" = .Released,
        "record_keys key" = .Released,
        "record_keys value" = .Unreleased,
        "record_keys m" = .Released,
        "removed_value m" = .Released,
        "named_map m" = .Released,
        "allocator_map from_key" = .Released,
        "allocator_map from_value" = .Temp,
        "allocator_map m" = .Released,
        "store_entries held.lookup" = .Released,
        "nested_map inner" = .Released,
        "nested_map outer" = .Released,
    }
    checked:=make(map[string]bool)
    for alloc,i in idx.allocations {
        name:=catalog.entries[alloc.site.entry].name
        if name=="allocator_map" {
            kinds:=bit_set[e.Memory_Allocator_Kind]{.Context}
            if alloc.site.label=="from_value" { kinds={.Temp} }
            testing.expect_value(t,o.allocations[i].allocators,kinds)
        }
        // The two calls to fresh share an allocation site. Below we assert
        // separate owner evidence for the two actual returned values.
        if name=="fresh" { continue }
        want,ok:=clones[alloc.site.text]
        if ok { checked[alloc.site.text]=true }
        else {
            key:=fmt.tprintf("%s %s",name,alloc.site.label)
            want,ok=others[key]; checked[key]=true
        }
        testing.expectf(t,ok && o.allocations[i].fate==want,"%s: %s got %v, want %v",name,alloc.site.text,o.allocations[i].fate,want)
    }
    testing.expect_value(t,len(checked),len(clones)+len(others))

    Status :: e.Memory_Owner_Status
    statuses:=map[string]Status{"Holder.kept"=.No_Release,"Holder.cleared"=.Released,
        "Holder.both"=.Partial_Release,"Holder.first"=.No_Release,"Holder.second"=.Released,
        "Holder.pair"=.Partial_Release,"Holder.returned"=.Released,"Holder.lookup"=.Partial_Release}
    release_for:=map[string][]string{"Holder.cleared"={"delete(e.text)"},"Holder.both"={"delete(held.both.text)"},"Holder.second"={"delete(held.second)"},
        "Holder.pair"={"delete(held.pair.text)"},"Holder.returned"={"delete(held.returned.text)"},"Holder.lookup"={"delete(key)","delete(key)","delete(key)","delete(held.lookup)"}}
    for owner in o.owners {
        want,exists:=statuses[owner.label]
        testing.expectf(t,exists && owner.status==want,"%s is %v, want %v",owner.label,owner.status,want)
        delete_key(&statuses,owner.label)
        sites:[dynamic]string
        for ri in owner.releases { append(&sites,idx.releases[ri].site.text) }
        memory_overview_expect(t,sites[:],release_for[owner.label])
        testing.expect_value(t,len(owner.unreleased_stores),int(want!=.Released))
    }
    testing.expect_value(t,len(statuses),0)
    warnings:[dynamic]string
    for w in o.warnings { if w.kind==.No_Release { append(&warnings,w.site.label) } }
    slice.sort(warnings[:])
    memory_overview_expect(t,warnings[:],{"held.both","held.first","held.kept","held.lookup[k]","held.pair"})
}
