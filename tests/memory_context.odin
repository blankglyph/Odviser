package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_allocator_identity_across_calls_and_threads :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_context"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    o:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!o.limited)
    // The optional worker frees through either the default heap or the
    // supplied arena. Only the heap accepts that individual free.
    testing.expect_value(t,len(o.warnings),1)
    for w in o.warnings {
        testing.expect_value(t,w.kind,e.Memory_Warning_Kind.Possible_Release)
        testing.expect_value(t,catalog.entries[w.site.entry].name,"optional_worker")
        testing.expect_value(t,w.site.label,"optional_regular")
    }

    // Each row must contain exactly the allocations backed by that store.
    seen:=make(map[string]bool)
    for group in o.allocators {
        labels:[dynamic]string
        for i in group.allocations { append(&labels,idx.allocations[i].site.label) }
        slice.sort(labels[:])
        key:=group.label
        if group.kind==.Temp && group.has_site { key=group.site.label }
        switch key {
        case "bytes": memory_overview_expect(t,labels[:],{"data"})
        case "other": memory_overview_expect(t,labels[:],{"kept"})
        case "scratch":
            if catalog.entries[group.site.entry].name=="guard_under_override" { key="guard scratch"; memory_overview_expect(t,labels[:],{"_"}) }
            else { memory_overview_expect(t,labels[:],{"fmt.tprintf","p","strings.clone"}) }
        case "ordinary_arena": memory_overview_expect(t,labels[:],{"ordinary"})
        case "temp_arena": memory_overview_expect(t,labels[:],{"formatted"})
        case "shared_arena": memory_overview_expect(t,labels[:],{"copied_temp"})
        case "optional_arena": memory_overview_expect(t,labels[:],{"optional_regular","optional_temp"})
        case "context.allocator": memory_overview_expect(t,labels[:],{"optional_regular","restored_heap"})
        case "context.temp_allocator": memory_overview_expect(t,labels[:],{"after","before","owner_temp","parent_temp","recursive_temp"})
        case "worker": memory_overview_expect(t,labels[:],{"child_temp"})
        case "copied_worker": memory_overview_expect(t,labels[:],{"copied_temp","restored_temp"})
        case "optional_worker": memory_overview_expect(t,labels[:],{"optional_temp"})
        case: testing.expectf(t,false,"Unexpected allocator %s",key)
        }
        testing.expectf(t,!seen[key],"Duplicate allocator %s",key); seen[key]=true
    }
    testing.expect_value(t,len(seen),13)

    checked:=0
    for reset,i in idx.resets {
        procedure:=catalog.entries[reset.site.entry].name
        f:=e.cleanup_findings(&idx,i)
        testing.expect(t,!f.limited)
        sites:=memory_overview_labels(&catalog,f,.Allocation)
        reads:=memory_overview_labels(&catalog,f,.Later_Read)
        switch procedure {
        case "direct_only":
            if reset.site.deferred { continue }
            memory_overview_expect(t,sites,{"data"}); memory_overview_expect(t,reads,{"data"})
        case "temp_override":
            if reset.site.label=="scratch" {
                memory_overview_expect(t,sites,{"fmt.tprintf","p","strings.clone"})
                memory_overview_expect(t,reads,{"p","via_default","via_indirect_default","via_pointer"})
            } else { memory_overview_expect(t,reads,{"after","before"}) }
        case "worker":
            memory_overview_expect(t,sites,{"child_temp"}); memory_overview_expect(t,reads,{"child_temp"})
        case "spawner","copy_spawner":
            own:="parent_temp" if procedure=="spawner" else "owner_temp"
            testing.expect(t,slice.contains(sites,own)); memory_overview_expect(t,reads,{own})
            for child in ([]string{"child_temp","copied_temp","restored_temp","formatted"}) { testing.expect(t,!slice.contains(sites,child)) }
        case "start_in_arena":
            if reset.site.label=="ordinary_arena" { memory_overview_expect(t,sites,{"ordinary"}) }
            else { memory_overview_expect(t,sites,{"formatted"}) }
        case: testing.expectf(t,false,"Unexpected reset in %s",procedure)
        }
        checked+=1
    }
    testing.expect_value(t,checked,8)
}
