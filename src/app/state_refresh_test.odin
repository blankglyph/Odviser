package main

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

when ODIN_TEST {
    @test
    state_file_selection_during_refresh :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t); defer switch_test_close(a)
        state_request(a,{file=file,offset=strings.index(STATE_SAMPLE,"value,")})
        service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.result.writers==2) { return }
        tab:=a.tabs.active
        refresh_index(a)
        gate:bool; hold_catalog_index(a,&gate)
        defer sync.atomic_store(&gate,true)
        // A file row can be available before its declarations. Open a new
        // Source tab without replacing the parked State tab or its key.
        catalog_tree_select(a,{kind=.File,source_file=file,entry_index= -1})
        if !testing.expect(t,a.tabs.request.kind==.Explorer) { return }
        service_editor_tab_request(a)
        testing.expect(t,a.catalog==nil && state_page(a)==nil && a.source_location.file==file)
        testing.expect(t,a.tabs.items[tab].state_page==p && p.key.field=="value")
        a.tabs.request={kind=.Close,index=tab}
        service_editor_tab_request(a)
        testing.expect(t,a.tabs.request.kind==.None && a.tabs.active==tab && a.source_location.file==file)
        sync.atomic_store(&gate,true)
        thread.join(a.index_job.worker)
        service_index_job(a)
        testing.expect(t,a.catalog!=nil && a.source_location.file==file && a.state_explorer.build==nil)
    }
}
