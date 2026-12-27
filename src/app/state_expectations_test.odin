package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    STATE_EXPECTATION_SAMPLE :: `package probe
leaf :: proc(r:^int) { _=r^ }
observe :: proc(p:^int) { leaf(p) }
`

    @test
    state_expectations_survive_reopen_and_edits :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        first,file:=state_fixture(t,STATE_EXPECTATION_SAMPLE)
        home,root:=strings.clone(first.local_root),strings.clone(first.root)
        {
            defer switch_test_close(first)
            state_request(first,{contracts=true}); service_editor_tab_request(first)
            list:=await_state(t,first)
            if !testing.expect(t,list!=nil && len(list.rows)==0) { return }
            d:=state_input_entry(first,"observe")
            state_request(first,{parameter={d,0}}); service_editor_tab_request(first)
            p:=await_state(t,first)
            if !testing.expect(t,p!=nil && p.inputs.effect==.Read_Only) { return }
            testing.expect(t,memory_overview_click_text(first,state_test_panel,"Expect read-only",true))
            if !testing.expect(t,len(list.rows)==1 && list.review.counts[.Verified]==1) { return }
            testing.expect(t,first.state_explorer.builds==1 && first.state_explorer.queries==2 && p.inputs.parameter.contract==0)
            ui.begin(&first.ui); state_test_panel(first); ui.end(&first.ui)
            testing.expect(t,map_test_text(first,"Expected read-only",false) && map_test_text(first,"Remove expectation"))
            saved:=report_test_text(t,e.state_expectations_path(root))
            testing.expect(t,!strings.contains(saved,root) && strings.contains(saved,"main.odin"))
            testing.expect_value(t,report_test_text(t,file),STATE_EXPECTATION_SAMPLE)
        }
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        a.memory_preload_disabled=true
        // A reopened catalog can intentionally leave syntax detached until
        // the first State request. Wait only for its declarations.
        for _ in 0..<2000 {
            service_index_job(a)
            if a.catalog!=nil { break }
            time.sleep(time.Millisecond)
        }
        if !testing.expect(t,a.catalog!=nil) { return }
        ensure_editor_tab(a)
        testing.expect_value(t,a.state_explorer.builds,0)
        state_request(a,{contracts=true}); service_editor_tab_request(a)
        list:=await_state(t,a)
        if !testing.expect(t,list!=nil && list.review!=nil && list.review.counts[.Verified]==1) { return }
        edited,_:=strings.replace_all(STATE_EXPECTATION_SAMPLE,"_=r^","r^=4")
        testing.expect(t,os.write_entire_file(file,e.cat("// moved down\n",edited))==nil)
        refresh_index(a)
        testing.expect(t,list.review==nil && len(list.rows)==0)
        list=await_state(t,a)
        if !testing.expect(t,list.review.counts[.Violated]==1 && strings.contains(a.status,"1 violated")) { return }
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Needs review only",true))
        testing.expect(t,len(list.rows)==1 && state_row_source(list,list.rows[0]).line==4)
        state_activate_row(a,list,0,false); service_editor_tab_request(a)
        proof:=await_state(t,a)
        if !testing.expect(t,proof.inputs.effect==.Indirect && len(proof.rows)==2) { return }
        testing.expect(t,state_row_source(proof,proof.rows[1]).line==3)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Remove expectation",true))
        testing.expect(t,len(list.rows)==0 && len(proof.rows)==2 && proof.inputs.effect==.Indirect)
        testing.expect(t,a.state_explorer.builds==2 && a.state_explorer.explanations==1)
        view:=e.state_project_contracts(proof.inputs.index)
        testing.expect(t,view.problem=="" && len(view.contracts)==0)
    }

    @test
    state_expectations_stale_protected_and_invalid :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,_:=state_fixture(t,STATE_EXPECTATION_SAMPLE); defer switch_test_close(a)
        item:=e.State_Expectation{"main.odin","probe","missing","p",1}
        testing.expect_value(t,e.save_state_expectation(a.root,a.persistence.owner,item,true),"")
        state_request(a,{contracts=true}); service_editor_tab_request(a)
        list:=await_state(t,a)
        if !testing.expect(t,len(list.rows)==1 && list.review.counts[.Invalid]==1) { return }
        state_activate_row(a,list,0,false)
        testing.expect(t,a.tabs.request.kind!=.StateSite && a.tabs.request.kind!=.State)
        a.protected_project=true
        state_edit_expectation(a,item,false)
        testing.expect(t,len(list.rows)==1)
        a.protected_project=false
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Remove saved",true))
        testing.expect(t,len(list.rows)==0)
        path:=e.state_expectations_path(a.root)
        testing.expect(t,os.write_entire_file(path,"{")==nil)
        refresh_index(a); list=await_state(t,a)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,list.review.problem!="" && map_test_text(a,"Partial",false))
        state_edit_expectation(a,item,true)
        testing.expect_value(t,report_test_text(t,path),"{")
    }
}
