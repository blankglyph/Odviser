#+feature dynamic-literals
package acceptance

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:testing"
import e "../src/engine"

// The unsafe examples are indexed as source. Only tracker_runtime_contract
// below executes allocator operations, using matching live pointers.
@test
memory_allocator_wrapper_provenance :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_wrappers"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    testing.expect(t,!o.limited)
    for _,info in idx.interfaces { testing.expect(t,c.entries[info.site.entry].name!="configure_local") }
    groups:=make(map[string]int)
    for g,i in o.allocators { groups[g.label]=i }
    group :: proc(t:^testing.T,o:^e.Memory_Overview,groups:map[string]int,name:string)->e.Memory_Allocator {
        i,ok:=groups[name]; testing.expectf(t,ok,"Missing group %s",name)
        return o.allocators[i]
    }
    heap:=group(t,&o,groups,"Tracking · heap_tracker.t")
    testing.expect_value(t,heap.caps[.Free],.Supported); testing.expect_value(t,heap.caps[.Free_All],.Unsupported)
    testing.expect_value(t,heap.caps[.Resize_Non_Zeroed],.Supported); testing.expect_value(t,heap.caps[.Query_Info],.Supported)
    testing.expect_value(t,heap.backing_allocator,groups["context.allocator"])
    a:=group(t,&o,groups,"Tracking · arena_tracker.t")
    testing.expect_value(t,a.caps[.Free],.Unsupported); testing.expect_value(t,a.caps[.Free_All],.Supported)
    testing.expect_value(t,a.internals_allocator,heap.backing_allocator)
    testing.expect_value(t,heap.caps[.Query_Features],.Supported)
    testing.expect_value(t,len(a.resets),1); testing.expect(t,len(heap.resets)==0)
    outer:=group(t,&o,groups,"Tracking · nested.outer")
    testing.expect_value(t,outer.backing_allocator,groups["Tracking · nested.inner"])
    custom:=group(t,&o,groups,"Custom · custom.a")
    testing.expect_value(t,custom.caps[.Resize],.Unsupported); testing.expect_value(t,custom.caps[.Resize_Non_Zeroed],.Unsupported)
    testing.expect_value(t,custom.caps[.Free],.Supported); testing.expect_value(t,custom.caps[.Free_All],.Unsupported)
    delegate:=group(t,&o,groups,"Custom · custom_delegate.a")
    testing.expect_value(t,delegate.backing_allocator,heap.backing_allocator)
    unknown:=group(t,&o,groups,"Opaque · opaque.a")
    for cap in unknown.caps { testing.expect_value(t,cap,.Unknown) }
    testing.expect_value(t,unknown.backing_allocator,-1)
    mixed:=group(t,&o,groups,"Tracking · mixed_backing.t")
    testing.expect_value(t,len(mixed.interface.parents),2); testing.expect_value(t,mixed.caps[.Free],.Conditional)
    testing.expect_value(t,mixed.caps[.Free_All],.Conditional); testing.expect_value(t,mixed.caps[.Resize],.Supported)
    testing.expect_value(t,mixed.internals_allocator,groups["Caller’s context.allocator (heap by default)"])
    testing.expect_value(t,heap.internals_allocator,mixed.internals_allocator)
    noop:=group(t,&o,groups,"Custom · noop.h")
    testing.expect_value(t,noop.caps[.Free],.No_Effect); testing.expect_value(t,len(noop.resets),0)
    inherited:=group(t,&o,groups,"Tracking · inherited_context.track")
    testing.expect_value(t,inherited.backing_allocator,heap.internals_allocator)
    testing.expect_value(t,inherited.caps[.Free],.Unknown); testing.expect_value(t,inherited.caps[.Free_All],.Unknown)
    reject:=group(t,&o,groups,"Tracking · rejected_allocation.t")
    attempts:=idx.failed_allocator_requests[reject.identity]
    testing.expect_value(t,len(reject.allocations),0); testing.expect_value(t,len(attempts),1)
    caller_groups:=make(map[string]e.Memory_Fate)
    for alloc,i in idx.allocations { if c.entries[alloc.site.entry].name=="tracked_value" {
        for outcome in o.allocations[i].outcomes {
            testing.expect(t,outcome.call!=0)
            caller_groups[o.allocators[outcome.allocator].label]=outcome.fate
        }
    } }
    testing.expect_value(t,len(caller_groups),2)
    testing.expect_value(t,caller_groups["Tracking · caller_handles.heap_track"],.Released)
    testing.expect_value(t,caller_groups["Tracking · caller_handles.arena_track"],.Arena)
    Release :: struct { effect:e.Memory_Release_Effect, route:e.Allocator_Release_Route }
    releases:=map[string]Release{
        "explicit_free_modes mem.free_bytes(a,h)"={.Effective,.Normal},
        "explicit_free_modes mem.free_with_size(size=32,allocator=h,ptr=b)"={.Effective,.Normal},
        "resize_between_trackers free(grown,h2)"={.Effective,.Resize_Result},
        "caller_handles free(kept,mem.tracking_allocator(&heap_track))"={.Effective,.Normal},
        "caller_handles free(held,mem.tracking_allocator(&arena_track))"={.Rejected,.Normal},
        "heap_tracker free(p,tracked)"={.Effective,.Normal}, "arena_tracker delete(values,tracked)"={.Rejected,.Normal},
        "nested free(kept,handle)"={.Effective,.Normal}, "nested free(wrong,handle)"={.Mismatch,.Wrong_Handle},
        "nested free(forgotten,inner_allocator)"={.Rejected,.Forgotten},
        "nested free(wrong,inner_allocator)"={.Effective,.Normal}, "cleared free(p,tracked)"={.Rejected,.Forgotten},
        "custom free(p,a)"={.Effective,.Normal}, "opaque free(p,a)"={.Possible,.Normal},
        "resize_paths mem.resize(p,1,0,allocator=tracked)"={.Effective,.Normal},
        "retain_records free(p,h)"={.Rejected,.Possibly_Forgotten},"forget_records free(p,h)"={.Rejected,.Forgotten},
        "noop free(p,h)"={.Rejected,.Normal},"mixed_backing free(p,h)"={.Possible,.Normal},
        "bypass free(p,heap)"={.Effective,.Bypassed}, "custom_delegate free(p,a)"={.Effective,.Normal},
    }
    for rel,i in idx.releases {
        key:=fmt.tprintf("%s %s",c.entries[rel.site.entry].name,rel.site.text)
        if want,ok:=releases[key]; ok {
            testing.expectf(t,want==Release{o.release_effects[i],o.release_routes[i]},"%s: %v, %v",key,o.release_effects[i],o.release_routes[i])
            delete_key(&releases,key)
        }
    }
    testing.expectf(t,len(releases)==0,"Missing releases %v",releases)
    expected:=map[string]e.Memory_Fate{"cleared"=.Unreleased,"separate_metadata"=.Unreleased,"opaque"=.Possibly_Released,
        "resize_between_trackers"=.Released,"resize_variants"=.Released,"noop"=.Unreleased,"mixed_backing"=.Possibly_Released,"heap_tracker"=.Released,"arena_tracker"=.Arena,"nested_arena"=.Arena,"bypass"=.Released,"resize_paths"=.Released}
    for alloc,i in idx.allocations {
        key:=c.entries[alloc.site.entry].name
        if fate,ok:=expected[key]; ok { testing.expect_value(t,o.allocations[i].fate,fate); delete_key(&expected,key) }
    }
    testing.expect(t,len(expected)==0)
    borrows:=map[string]e.Memory_Borrow_State{"arena_resize old[0]"=.Observed,"arena_resize old[1]"=.Reset,"noop alias^"=.Observed,"arena_tracker view[0]"=.Observed,"arena_tracker view[1]"=.Reset,
        "nested_arena view[0]"=.Reset,"resize_paths alias^"=.Released}
    failed,success:=false,false
    resize_states:=make([dynamic]e.Memory_Borrow_State)
    for b in o.borrows {
        key:=fmt.tprintf("%s %s",c.entries[b.use.entry].name,b.use.text)
        if state,ok:=borrows[key]; ok { testing.expect_value(t,b.state,state); delete_key(&borrows,key) }
        if c.entries[b.use.entry].name=="resize_variants" && b.use.text=="alias^" { append(&resize_states,b.state) }
        if c.entries[b.use.entry].name=="fallback_resize" {
            if b.state==.Observed { failed=true } else if b.state==.May_Move && b.possible { success=true }
        }
    }
    testing.expect(t,len(borrows)==0 && failed && success)
    if testing.expect_value(t,len(resize_states),2) {
        testing.expect_value(t,resize_states[0],.Observed); testing.expect_value(t,resize_states[1],.Released)
    }
    metadata,bad_log,ledger_tracker:=false,false,false
    for row in o.bookkeeping {
        name:=o.allocators[row.wrapper].label
        if name=="Tracking · separate_metadata.t" && row.field=="allocation_map" {
            testing.expect_value(t,len(row.growth),1); testing.expect_value(t,len(row.destroy),1)
            testing.expect_value(t,row.destroy_effect,.Unsupported); testing.expect_value(t,len(row.resets),1)
            testing.expect_value(t,o.allocators[row.funding].kind,.Arena); metadata=true
        }
        if name=="Tracking · ledger_tracker.book" && row.field=="allocation_map" {
            testing.expect_value(t,len(row.growth),1); ledger_tracker=true
        }
        if row.field=="bad_free_array" {
            if name=="Tracking · nested.outer" {
                if testing.expect_value(t,len(row.growth),1) { testing.expect_value(t,row.growth[0].text,"free(wrong,handle)") }
                bad_log=true
            } else { testing.expect_value(t,len(row.growth),0) }
        }
    }
    testing.expect(t,metadata && bad_log && ledger_tracker)
}

@test
tracker_runtime_contract :: proc(t:^testing.T) {
    heap:=runtime.heap_allocator()
    h:mem.Tracking_Allocator
    mem.tracking_allocator_init(&h,heap,heap); defer mem.tracking_allocator_destroy(&h)
    tracked:=mem.tracking_allocator(&h)
    bytes,err:=mem.alloc_bytes(32,allocator=tracked)
    testing.expect_value(t,err,nil); testing.expect_value(t,len(h.allocation_map),1)
    // The advertised bit is set even though the backing heap rejects it.
    testing.expect(t,.Free_All in mem.query_features(tracked))
    testing.expect_value(t,free_all(tracked),.Mode_Not_Implemented)
    testing.expect_value(t,len(h.allocation_map),1)
    grown,grow_err:=mem.resize_bytes(bytes,96,allocator=tracked)
    testing.expect_value(t,grow_err,nil); testing.expect_value(t,len(h.allocation_map),1)
    testing.expect_value(t,delete(grown,tracked),nil); testing.expect_value(t,len(h.allocation_map),0)
    storage:[4096]u8; arena:mem.Arena; tracker:mem.Tracking_Allocator
    mem.arena_init(&arena,storage[:]); backend:=mem.arena_allocator(&arena)
    mem.tracking_allocator_init(&tracker,backend,heap); defer mem.tracking_allocator_destroy(&tracker)
    handle:=mem.tracking_allocator(&tracker)
    live,alloc_err:=mem.alloc_bytes(32,allocator=handle); testing.expect_value(t,alloc_err,nil)
    testing.expect_value(t,delete(live,handle),.Mode_Not_Implemented)
    testing.expect_value(t,len(tracker.allocation_map),1); testing.expect_value(t,free_all(handle),nil)
    testing.expect_value(t,len(tracker.allocation_map),0)
}
