package acceptance

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

memory_overview_labels :: proc(catalog:^e.Catalog,f:e.Cleanup_Findings,kind:e.Cleanup_Kind) -> []string {
    labels:[dynamic]string
    for item in f.items { if item.kind==kind { append(&labels,item.site.label) } }
    slice.sort(labels[:])
    return labels[:]
}
memory_overview_reset :: proc(catalog:^e.Catalog,idx:^e.Cleanup_Index,procedure:string) -> int {
    for reset,i in idx.resets { if catalog.entries[reset.site.entry].name==procedure { return i } }
    return -1
}
memory_overview_expect :: proc(t:^testing.T,got,want:[]string,loc:=#caller_location) {
    testing.expectf(t,slice.equal(got,want),"got %v, want %v",got,want,loc=loc)
}

@test
memory_overview_temp_virtual_defaults_and_growth :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/memory_overview")
    catalog:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    testing.expect_value(t,len(idx.resets),5)

    // free_all(context.temp_allocator) is a reset of the shared temp arena.
    frame:=memory_overview_reset(&catalog,&idx,"frame")
    testing.expect(t,frame>=0 && !idx.resets[frame].scoped)
    if frame>=0 {
        f:=e.cleanup_findings(&idx,frame)
        allocations:=memory_overview_labels(&catalog,f,.Allocation)
        for label in ([]string{"state.title","line","upper","before"}) {
            testing.expectf(t,slice.contains(allocations,label),"frame reset misses %s in %v",label,allocations)
        }
        testing.expect(t,!slice.contains(allocations,"kept"),"scoped retires kept before returning and cannot call frame while kept is live")
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.At_Reset),{"line","state.title","upper"})
    }
    // A temp guard retires its own scope and callees, not other procedures.
    if scoped:=memory_overview_reset(&catalog,&idx,"scoped"); testing.expect(t,scoped>=0 && idx.resets[scoped].scoped) {
        memory_overview_expect(t,memory_overview_labels(&catalog,e.cleanup_findings(&idx,scoped),.Allocation),{"_","kept"})
    }
    // arena_temp_end retires what the region allocated, not earlier storage.
    if regions:=memory_overview_reset(&catalog,&idx,"regions"); testing.expect(t,regions>=0 && idx.resets[regions].scoped) {
        f:=e.cleanup_findings(&idx,regions)
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.Allocation),{"inside"})
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.Later_Read),{"inside"})
    }
    // virtual.arena_destroy on a receiver field finds the allocation in setup.
    if teardown:=memory_overview_reset(&catalog,&idx,"teardown"); testing.expect(t,teardown>=0) {
        f:=e.cleanup_findings(&idx,teardown)
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.Allocation),{"state.lookup"})
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.External_Store),{"state.lookup"})
    }
    // An omitted `allocator := context.allocator` receives the caller's arena.
    if caller:=memory_overview_reset(&catalog,&idx,"defaults_caller"); testing.expect(t,caller>=0) {
        f:=e.cleanup_findings(&idx,caller)
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.Allocation),{"strings.clone"})
        memory_overview_expect(t,memory_overview_labels(&catalog,f,.Later_Read),{"copied"})
    }

    o:=e.memory_overview(&idx,&catalog)
    kinds:[e.Memory_Allocator_Kind]int
    for a in o.allocators {
        kinds[a.kind]+=1
        names:[dynamic]string
        for i in a.allocations { append(&names,idx.allocations[i].site.label) }
        switch a.kind {
        case .Temp: testing.expect_value(t,len(a.allocations),6)
        case .Context:
            // Growth of a zero container allocates with the context allocator.
            for label in ([]string{"list","fmt.aprintf","strings.clone"}) { testing.expectf(t,slice.contains(names[:],label),"context allocator misses %s in %v",label,names) }
        case .External: testing.expectf(t,false,"Unexpected external allocator %s",a.label)
        case .Arena,.Caller:
        }
        if a.kind==.Arena && a.label=="State.arena" { testing.expect_value(t,len(a.allocations),1) }
    }
    testing.expect_value(t,kinds[.Temp],1); testing.expect_value(t,kinds[.Context],1); testing.expect_value(t,kinds[.Arena],3)

    status:=make(map[string]e.Memory_Owner_Status)
    for owner in o.owners { status[owner.label]=owner.status }
    testing.expect_value(t,len(o.owners),5)
    testing.expect_value(t,status["State.title"],e.Memory_Owner_Status.Temp_Escape)
    testing.expect_value(t,status["State.names"],e.Memory_Owner_Status.Temp_Escape)
    testing.expect_value(t,status["State.lookup"],e.Memory_Owner_Status.Temp_Escape)
    testing.expect_value(t,status["State.label"],e.Memory_Owner_Status.No_Release)
    // No indexed call establishes that setup and teardown receive the same State.
    testing.expect_value(t,status["State.cache"],e.Memory_Owner_Status.Possibly_Released)

    escapes,missing,results,others:[dynamic]string
    for w in o.warnings {
        #partial switch w.kind {
        case .Temp_Escape: append(&escapes,w.site.label)
        case .No_Release: append(&missing,w.site.label)
        case .Context_Result: append(&results,w.site.label)
        case: append(&others,fmt.tprintf("%v %s",w.kind,w.site.label))
        }
    }
    // zero_container appends to a dynamic array it never deletes.
    memory_overview_expect(t,others[:],{"Unreleased list"})
    slice.sort(escapes[:])
    memory_overview_expect(t,escapes[:],{"state.lookup[upper]","state.names","state.title"})
    memory_overview_expect(t,missing[:],{"state.label"})
    // identity passes memory through and make_copy takes an allocator.
    memory_overview_expect(t,results[:],{"build_label"})

    // strings.to_upper is recognized from its indexed signature alone.
    plain:=e.build_catalog(root,&e.Config{})
    plain_idx:=e.build_cleanup_index(&plain)
    for alloc in plain_idx.allocations { testing.expect(t,alloc.site.label!="upper") }
}

// Releases: destroy procedures, container elements, uses and releases after
// a release, early returns, and allocator mismatches.
@test
memory_overview_releases_and_ownership :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_release"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    o:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!o.limited)

    got:[dynamic]string
    for w in o.warnings { append(&got,fmt.tprintf("%v %s in %s",w.kind,w.site.label,catalog.entries[w.site.entry].name)) }
    slice.sort(got[:])
    memory_overview_expect(t,got[:],{
        "Allocator_Mismatch holder.buffer in holder_mismatch",
        "Allocator_Mismatch s in wrong_allocator",
        "Arena_Release t in wrong_allocator",
        "Context_Result entry_heap in entry_heap",
        "Context_Result export_build in export_build",
        "Context_Result item_make in item_make",
        "Double_Free s in double_free",
        "Possible_Release entry.text in release_with",
        "Unreleased dropped in entries_partial",
        "Unreleased dropped.text in entries_partial",
        "Unreleased lost in leaks",
        "Unreleased strings.clone in leaks",
        "Use_After_Free item in use_after_destroy",
        "Use_After_Free p in use_after_free",
    })

    fates:=make(map[string]e.Memory_Fate)
    for alloc,i in idx.allocations { fates[fmt.tprintf("%s %s",catalog.entries[alloc.site.entry].name,alloc.site.label)]=o.allocations[i].fate }
    // A constructor's fields are released by the destroy procedure, and
    // strings freed in a loop over their container count as released.
    for key in ([]string{"item_make item.name","item_make strings.clone","elements_freed strings.clone","leaks words","early_return s",
                         "export_build result.title","export_build key","export_build message","clone_into copy",
                         "entry_heap entry","entry_heap entry.text","entries_partial kept","entries_partial kept.text",
                         "entry_pair left","entry_pair right","entry_pair left.text","entry_pair right.text",
                         "snapshot_update snapshot.language","release_with entry"}) {
        testing.expectf(t,fates[key]==.Released,"%s is %v",key,fates[key])
    }
    testing.expect_value(t,fates["wrong_allocator s"],e.Memory_Fate.Arena)
    testing.expect_value(t,fates["entry_temp strings.clone"],e.Memory_Fate.Temp)
    // The entry itself uses the default heap. The allocator passed to
    // delete(entry.text, allocator) has no indexed caller to establish its capability.
    testing.expect_value(t,fates["release_with entry.text"],e.Memory_Fate.Possibly_Released)

    // These entry points have no caller tying their receiver to the destroy
    // procedure. Only the two direct item_make callers establish a release.
    testing.expect_value(t,fates["registry_add r.title"],e.Memory_Fate.Possibly_Released)
    testing.expect_value(t,fates["export_callback export.title"],e.Memory_Fate.Possibly_Released)
    testing.expect_value(t,fates["item_make item"],e.Memory_Fate.Mixed)
    for a,i in idx.allocations {
        if catalog.entries[a.site.entry].name!="item_make" || a.site.label!="item" { continue }
        for outcome in o.allocations[i].outcomes {
            caller:=catalog.entries[idx.call_sites[outcome.call].entry].name
            expected:=e.Memory_Fate.Possibly_Released if caller=="registry_add" else e.Memory_Fate.Released
            testing.expect_value(t,outcome.fate,expected)
        }
    }
    for owner in o.owners {
        expected:=e.Memory_Owner_Status.Possibly_Released if owner.label=="Registry.items" || owner.label=="Registry.title" else e.Memory_Owner_Status.Released
        testing.expectf(t,owner.status==expected,"%s is %v",owner.label,owner.status)
    }
    for p in o.procedures {
        name:=catalog.entries[p.entry].name
        switch name {
        case "item_destroy": memory_overview_expect(t,p.frees[:],{"item"})
        case "entry_free": memory_overview_expect(t,p.frees[:],{"entry"})
        case: testing.expectf(t,len(p.frees)==0,"%s frees %v",name,p.frees)
        }
        testing.expectf(t,p.returns_memory==(name=="item_make" || name=="export_build" || name=="entry_heap"),"%s returns memory: %v",name,p.returns_memory)
    }
}

// Calls through procedure values, thread workers, and C callbacks reach
// their procedures, so every field access resolves to known objects.
@test
memory_overview_callbacks_and_threads :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_callbacks"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    o:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!o.limited)

    fallback:[dynamic]string
    for field in idx.fields { if idx.fallback[field.node] { append(&fallback,field.name) } }
    testing.expectf(t,len(fallback)==0,"type-level fallback for %v",fallback)

    fates:=make(map[string]e.Memory_Fate)
    for alloc,i in idx.allocations { fates[fmt.tprintf("%s %s",catalog.entries[alloc.site.entry].name,alloc.site.label)]=o.allocations[i].fate }
    for key in ([]string{"provider_make b","provider_make b.label","binding_name strings.clone",
                         "run_job job","run_job job.input","job_worker job.output",
                         "open_dialog dialog","dialog_done dialog.message"}) {
        testing.expectf(t,fates[key]==.Released,"%s is %v",key,fates[key])
    }
    async_warnings:=0
    for w in o.warnings {
        if w.kind==.Async_Lifetime {
            row:=o.async_lifetimes[w.async_row]
            testing.expect(t,w.possible && row.state==.Overlap)
            testing.expect_value(t,catalog.entries[row.target].name,"dialog_done")
            testing.expect_value(t,catalog.entries[w.site.entry].name,"dialog_free")
            testing.expect_value(t,w.site.text,"free(dialog)")
            async_warnings+=1
            continue
        }
        if w.kind==.Context_Result || w.kind==.Arena_Release { continue }
        testing.expectf(t,false,"unexpected %v %s in %s",w.kind,w.site.label,catalog.entries[w.site.entry].name)
    }
    testing.expect_value(t,async_warnings,1)
    for p in o.procedures {
        if catalog.entries[p.entry].name=="binding_release" { memory_overview_expect(t,p.frees[:],{"ctx"}) }
    }
}
