package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    STATE_CONTRACT_SAMPLE :: `package probe
Row :: struct { value:int }
store :: proc(r:^Row) { r.value = 3 }
// odviser:readonly a, b
test_pair :: proc(a,b:^Row) { _ = a.value; store(b) }
// odviser:readonly p
opaque :: proc(p:^Row,f:proc(^Row)) { f(p) }
// odviser:readonly missing
bad :: proc(p:^Row) {}
`

    @test
    state_contracts_reject_bad_saved_target :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        sample :: `package probe
// odviser:readonly p
mutate :: proc(p:^int) { when ODIN_OS==.Windows { p^=1 } }
`
        for target in ([]string{"windwos_amd64","windows_amd64"}) {
            home:=test_project_path(t,"state-target")
            root:=e.join_path(home,"project")
            testing.expect(t,os.make_directory_all(root)==nil)
            testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),sample)==nil)
            project:=e.new_project()
            project.config.target=target
            testing.expect_value(t,e.save_exploration_project(root,&project),"")
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            a.memory_preload_disabled=true
            index_cache_test_service(t,a)
            ensure_editor_tab(a)
            main_menu_run(a,.ReadOnlyContracts); service_editor_tab_request(a)
            p:=await_state(t,a)
            if !testing.expect(t,p!=nil && p.contracts) { return }
            d:=state_input_entry(a,"mutate")
            if !testing.expect(t,d!=nil) { return }
            if target=="windows_amd64" {
                testing.expect(t,p.review!=nil && p.review.counts[.Violated]==1)
                testing.expect(t,len(state_input_badges(a,d))==1)
                continue
            }
            testing.expect(t,p.review==nil && len(p.rows)==0 && strings.contains(p.error,target))
            ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,"Unsupported Odin target",false) && !map_test_text(a,"1 verified",false))
            testing.expect(t,len(state_input_badges(a,d))==0)
            open_state_input(a,{d,0})
            q:=await_state(t,a)
            testing.expect(t,q!=nil && q.inputs.parameter==nil && q.result.status!=.Ready && strings.contains(q.error,target))
        }
    }

    @test
    state_contract_list_filters_and_navigates :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,STATE_CONTRACT_SAMPLE); defer switch_test_close(a)
        testing.expect(t,main_menu_enabled(a,.ReadOnlyContracts) && a.state_explorer.build==nil)
        main_menu_run(a,.ReadOnlyContracts); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.contracts && len(p.rows)==4) { return }
        tab:=a.tabs.active
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"1 verified · 1 violated · 1 unverified · 1 invalid"))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Needs review only",true))
        if !testing.expect(t,p.issues_only && len(p.rows)==3) { return }
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Needs review only",true))
        testing.expect(t,!p.issues_only && len(p.rows)==4)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Needs review only",true))
        state_activate_row(a,p,2,false); service_editor_tab_request(a)
        testing.expect(t,a.source_location.file==file && a.source_view_target_line==8)
        state_activate_row(a,p,0,false); service_editor_tab_request(a)
        proof:=await_state(t,a)
        if !testing.expect(t,proof.inputs.effect==.Indirect && len(proof.rows)==2) { return }
        testing.expect(t,state_row_source(proof,proof.rows[1]).line==3)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"Contract violated",false))
        state_input_rows(a,proof,.Indirect,true)
        testing.expect(t,proof.rows[0].kind==.Contract && state_row_source(proof,proof.rows[0]).line==4)
        switch_editor_tab(a,tab)
        state_activate_row(a,p,1,false); service_editor_tab_request(a)
        gap:=await_state(t,a)
        testing.expect(t,gap.inputs.effect==.Unknown && gap.inputs.traces[.Unknown].hops[0].use.reason==.Call)
        switch_editor_tab(a,tab)
        state_activate_row(a,p,0,true); service_editor_tab_request(a)
        testing.expect(t,state_page(a)==nil && a.source_location.file==file && a.source_view_target_line==4)
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==3)
        a.view_mode=.VisualCode; open_procedure_root(a,state_input_entry(a,"test_pair"))
        ui.begin(&a.ui); state_test_inputs(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"Contract verified") && map_test_text(a,"Contract violated"))
    }

    @test
    state_contract_restore_and_recheck :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,STATE_CONTRACT_SAMPLE); defer switch_test_close(a)
        state_request(a,{contracts=true}); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p.contracts && len(p.rows)==4) { return }
        if !testing.expect_value(t,write_editor_workspace(a),"") { return }
        load_editor_workspace(a); _=restore_editor_workspace(a)
        service_state(a)
        p=state_page(a)
        if !testing.expect(t,p!=nil && p.paused && p.contracts && p.inputs.index==nil && a.state_explorer.build==nil) { return }
        p.paused=false
        p=await_state(t,a)
        testing.expect(t,p.inputs.index.contract_counts[.Violated]==1)
        changed,_:=strings.replace_all(STATE_CONTRACT_SAMPLE,"r.value = 3","_ = r.value")
        testing.expect(t,os.write_entire_file(file,changed)==nil)
        refresh_index(a)
        testing.expect(t,p.inputs.index==nil && len(p.rows)==0)
        p=await_state(t,a)
        testing.expect(t,p.inputs.index.contract_counts[.Verified]==2 && p.inputs.index.contract_counts[.Violated]==0)
        testing.expect(t,os.write_entire_file(file,STATE_CONTRACT_SAMPLE)==nil)
        refresh_index(a)
        p=await_state(t,a)
        testing.expect(t,p.inputs.index.contract_counts[.Violated]==1)
        invalid:=Workspace_Tab_State{mode=.Source,map_kind=.State,state_contracts=true,state_target=State_Key{file="main.odin",owner="Row",field="value"}}
        testing.expect(t,!valid_workspace_tab(&invalid))
    }
}
