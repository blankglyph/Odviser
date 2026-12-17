package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    STATE_SAMPLE :: `package probe
Row :: struct { value, unused: int }
first, second: Row
edit :: proc(x: ^Row) {
    x.value += 1
    x^ = {}
    copy := x^
    copy.value = 3
    _ = &x.value
    _ = x.value
}
reset :: proc() { second = {} }
`

    state_fixture :: proc(t:^testing.T) -> (^Editor,string) {
        home:=test_project_path(t,"state-editor")
        root:=e.join_path(home,"project")
        testing.expect(t,os.make_directory_all(root)==nil)
        file:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(file,STATE_SAMPLE)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"extra_test.odin"),"package probe\ntest_only :: proc(x:^Row) { x.value = 6 }\n")==nil)
        a:=switch_test_open(t,home,root)
        a.memory_preload_disabled=true
        index_cache_test_service(t,a)
        ensure_editor_tab(a)
        open_source(a,{file=file,line=1},.New_Tab)
        return a,file
    }

    await_state :: proc(t:^testing.T,a:^Editor) -> ^State_Page {
        for _ in 0..<4000 {
            service_index_job(a)
            service_state(a)
            p:=state_page(a)
            if p!=nil && (p.result.status==.Ready || p.error!="") { return p }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,false,"State query did not finish")
        return nil
    }

    state_test_panel :: proc(a:^Editor) { state_explorer_ui(a,state_page(a),1080,800) }

    @test
    state_editor_shared_results_filters_and_navigation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t); defer switch_test_close(a)
        service_state(a)
        testing.expect(t,a.state_explorer.build==nil && a.state_explorer.builds==0)
        original:=a.tabs.active
        selection:=state_outline_selection(a,source_outline_find(a.source_outline.symbols[:],"value"))
        testing.expect(t,selection.file==file)
        state_request(a,selection); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expectf(t,p!=nil && p.result.writers==2,"Result error %s",p.error) { return }
        testing.expect(t,p.key==State_Key{"main.odin","Row","value"} && p.result.scope_label=="All instances")
        testing.expect(t,p.visible_sites==4 && len(p.rows)==6)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Reads",true))
        testing.expect(t,p.filters.reads && p.visible_sites==5)
        p.filters.local=false; state_filter_rows(p)
        testing.expect(t,p.visible_sites==4)
        // A collapsed group and a different tab's filters must be independent.
        state_activate_row(a,p,0,false)
        testing.expect(t,len(p.rows)==3)
        state_activate_row(a,p,0,false)
        active:=a.tabs.active
        state_activate_row(a,p,1,false); service_editor_tab_request(a)
        testing.expect(t,a.tabs.active==active && a.source_view_target_line==5 && a.source_location.offset==strings.index(STATE_SAMPLE,"value +="))
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        state_activate_row(a,p,2,false); service_editor_tab_request(a)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        source_history_move(a,-1); testing.expect_value(t,a.source_view_target_line,5)
        source_history_move(a,1); testing.expect_value(t,a.source_view_target_line,6)
        state_activate_row(a,p,1,true); service_editor_tab_request(a)
        testing.expect(t,state_page(a)==nil && a.source_view_target_line==5)
        switch_editor_tab(a,original)
        state_request(a,state_outline_selection(a,source_outline_find(a.source_outline.symbols[:],"second")))
        service_editor_tab_request(a)
        second:=await_state(t,a)
        testing.expect(t,second.result.scope_label=="Global binding" && second.key.owner=="second" && second.result.writers==1)
        testing.expect(t,!second.filters.reads && second.filters.local)
        switch_editor_tab(a,active)
        for i in 0..<10 {
            service_state(a)
            ui.begin(&a.ui); state_explorer_ui(a,p,420+f32(i)*80,720); ui.end(&a.ui)
        }
        testing.expect(t,state_page(a)==p && p.filters.reads && !p.filters.local && p.selected==1)
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==2)
        testing.expect(t,a.cleanup_review.pending==nil && !a.cleanup_review.ready)
    }

    @test
    state_editor_scope_refresh_stale_and_rebind :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t); defer switch_test_close(a)
        source_symbol_pointer(a,5,strings.index(STATE_SAMPLE,"value +="),"value",true)
        request:=a.state_explorer.menu
        close_popup(a)
        state_request(a,request); service_editor_tab_request(a)
        a.include_tests=true; catalog_visibility_changed(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.result.writers==3 && p.result.scope.include_tests) { return }
        a.include_dependencies=true; catalog_visibility_changed(a)
        testing.expect(t,p.result.status!=.Ready)
        p=await_state(t,a)
        testing.expect(t,p.result.scope.include_dependencies && a.state_explorer.builds==3)
        testing.expect(t,os.write_entire_file(file,"// shifted\n"+STATE_SAMPLE)==nil)
        for r,i in p.rows {
            if r.kind==.Site && state_row_source(p,r).file==file {
                state_activate_row(a,p,i,true); service_editor_tab_request(a)
                break
            }
        }
        if !testing.expect(t,state_page(a)==p && strings.contains(p.error,"changed")) { return }
        refresh_index(a)
        p=await_state(t,a)
        if !testing.expectf(t,p.result.status==.Ready && p.result.writers==3,"Refresh error %s",p.error) { return }
        for row in p.result.occurrences {
            if row.site.kind==.Read_Write { testing.expect(t,row.site.source.line==6) }
        }
        testing.expect(t,os.write_entire_file(file,"package probe\nRow :: struct { removed:int }\n")==nil)
        refresh_index(a)
        p=await_state(t,a)
        testing.expect(t,p.error!="" && len(p.result.occurrences)==0 && len(p.rows)==0)
    }

    @test
    state_editor_cached_syntax_close_and_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t); defer switch_test_close(a)
        // Simulate a new session with a warm catalog and no attached trees.
        invalidate_tab_catalogs(a)
        a.catalog=nil; e.destroy_job(a.index_job); a.index_job=nil; e.destroy_syntax_store(&a.syntax_store)
        refresh_index(a)
        for !e.job_done(a.index_job) { time.sleep(time.Millisecond) }
        service_index_job(a); service_state(a); service_memory_preload(a)
        if !testing.expect(t,a.catalog!=nil && a.catalog.syntax_pending && !a.index_job.full_syntax_requested) { return }
        open_source(a,{file=file,line=1},.New_Tab)
        state_request(a,{file=file,offset=strings.index(STATE_SAMPLE,"value,")}); service_editor_tab_request(a)
        if !testing.expectf(t,a.index_job.full_syntax_requested && a.state_explorer.builds==0,"Pending syntax: %s",state_page(a).error) { return }
        p:=await_state(t,a)
        if !testing.expect(t,p.result.writers==2 && !a.catalog.syntax_pending) { return }
        a.include_tests=true; catalog_visibility_changed(a); service_state(a)
        close_editor_tab(a,a.tabs.active)
        for _ in 0..<1000 {
            service_state(a)
            if a.state_explorer.build==nil { break }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,a.state_explorer.build==nil && a.cleanup_review.pending==nil)
        state_request(a,{file=file,offset=strings.index(STATE_SAMPLE,"value,")}); service_editor_tab_request(a)
        testing.expect(t,a.state_explorer.build!=nil)
        next:=e.join_path(a.local_root,"another")
        testing.expect(t,os.make_directory_all(next)==nil && os.write_entire_file(e.join_path(next,"n.odin"),"package another\n")==nil)
        testing.expect(t,open_project_directory(a,next))
        testing.expect(t,a.state_explorer.build==nil && state_page(a)==nil)
    }

    @test
    state_editor_restore_pauses_and_rebinds_without_offsets :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t); defer switch_test_close(a)
        state_request(a,{file=file,offset=strings.index(STATE_SAMPLE,"value +=")})
        service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.result.writers==2) { return }
        state_activate_row(a,p,1,false); service_editor_tab_request(a)
        if !testing.expect_value(t,write_editor_workspace(a),"") { return }
        load_editor_workspace(a)
        _=restore_editor_workspace(a)
        service_state(a)
        restored:=state_page(a)
        if !testing.expect(t,restored!=nil && restored.paused && restored.key==State_Key{"main.odin","Row","value"}) { return }
        testing.expect(t,restored.token=={} && a.source_location=={} && a.state_explorer.build==nil)
        restored.paused=false
        p=await_state(t,a)
        testing.expect(t,p.result.status==.Ready && p.result.writers==2)
        bad:=Workspace_Tab_State{mode=.Source,map_kind=.State,state_target=State_Key{"../out.odin","Row","value"}}
        testing.expect(t,!valid_workspace_tab(&bad))
    }

    @test
    state_editor_type_field_keyboard_and_empty_filter :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t); defer switch_test_close(a)
        d:=e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::Row"))
        a.view_mode=.VisualCode
        open_type_root(a,d)
        if !testing.expect(t,len(a.type_view.description.members)==2) { return }
        state_request(a,{file=file,offset=a.type_view.description.members[0].name_source.offset})
        service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.result.writers==2) { return }
        ui.input_key_down(&a.ui,.DOWN)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        ui.input_key_up(&a.ui,.DOWN)
        testing.expect_value(t,p.selected,1)
        ui.input_key_down(&a.ui,.RETURN)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        ui.input_key_up(&a.ui,.RETURN)
        service_editor_tab_request(a)
        testing.expect(t,a.source_view_target_line==5 && state_page(a)==p)
        p.filters.writes=false; state_filter_rows(p)
        testing.expect(t,len(p.rows)==0)
        p.filters.addresses=true; state_filter_rows(p)
        testing.expect(t,len(p.rows)==2 && p.visible_sites==1)
        p.filters.gaps=true; state_filter_rows(p)
        testing.expect(t,len(p.rows)==0)
    }

    @test
    state_editor_partial_direct_query_navigates_diagnostics :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t,"state-diagnostics")
        root:=e.join_path(home,"project")
        testing.expect(t,os.make_directory_all(root)==nil)
        file:=e.join_path(root,"main.odin")
        text:=`package sample
import m "absent:model"
Row :: struct { value:int }
observe :: proc(r:Row, unknown:^Missing) {
    _ = r.value
    unknown.value = 3
    m.missing = 4
}
`
        testing.expect(t,os.write_entire_file(file,text)==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        a.memory_preload_disabled=true
        index_cache_test_service(t,a)
        ensure_editor_tab(a)
        open_source(a,{file=file,line=1},.New_Tab)
        state_request(a,{file=file,offset=strings.index(text,"value:int")})
        service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.result.project_incomplete && len(p.result.possible_destinations)==1) { return }
        testing.expect(t,p.result.writers==0 && p.result.readers==1 && len(p.rows)==0)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"No direct writes found in this scope"))
        testing.expect(t,map_test_text(a,"Missing collection: absent",false))
        p.filters.gaps=true; state_filter_rows(p)
        if !testing.expect(t,len(p.rows)>=2 && p.rows[0].kind==.Candidate) { return }
        state_activate_row(a,p,0,false); service_editor_tab_request(a)
        testing.expect(t,a.source_location.file==file && a.source_view_target_line==6)
        testing.expect(t,a.state_explorer.queries==1 && a.state_explorer.builds==1)
    }
}
