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

    state_fixture :: proc(t:^testing.T,source:=STATE_SAMPLE) -> (^Editor,string) {
        home:=test_project_path(t,"state-editor")
        root:=e.join_path(home,"project")
        testing.expect(t,os.make_directory_all(root)==nil)
        file:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(file,source)==nil)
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
        testing.expect(t,p.key==State_Key{"main.odin","Row","value",0} && p.result.scope_label=="All instances")
        testing.expect(t,p.visible_sites==4 && len(p.rows)==6)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Reads",true))
        testing.expect(t,p.filters.reads && p.visible_sites==5)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Include locals",true))
        testing.expect(t,!p.filters.local && p.visible_sites==4)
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
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"Direct sites") && map_test_text(a,"Diagnostics"))
        testing.expect(t,!map_test_text(a,"Through calls") && !map_test_text(a,"Include locals"))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Initializers",true))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Diagnostics",true))
        testing.expect(t,second.view==.Diagnostics && !map_test_text(a,"Initializers"))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Direct sites",true))
        testing.expect(t,second.view==.Direct && second.filters.initializers && second.filters.writes)
        switch_editor_tab(a,active)
        for i in 0..<10 {
            service_state(a)
            width:=420+f32(i)*80
            ui.begin(&a.ui); state_explorer_ui(a,p,a.graph_workspace.x+width,720); ui.end(&a.ui)
            for label in ([]string{"Direct sites","Through calls","Diagnostics","Writes","Reads","Initializers","Address taken","Include locals"}) {
                visible:=false
                for cmd in a.ui.commands {
                    text,ok:=cmd.variant.(ui.Command_Text)
                    if !ok || text.str!=label { continue }
                    visible=ui.contains(cmd.clip,text.pos) && text.pos.x+a.ui.text_width(text.font,label)<=cmd.clip.x+cmd.clip.w &&
                        text.pos.y+a.ui.text_height(text.font)<=cmd.clip.y+cmd.clip.h
                    break
                }
                testing.expectf(t,visible,"Missing or clipped %s at width %v",label,width)
            }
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
    state_scope_change_clears_active_and_parked_previews :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        source :: "package probe\nRow :: struct { value:int }\n"
        a,file:=state_fixture(t,source); defer switch_test_close(a)
        original:=a.tabs.active
        a.include_tests=true; catalog_visibility_changed(a)
        for _ in 0..<2 {
            switch_editor_tab(a,original)
            state_request(a,{file=file,offset=strings.index(source,"value:int")}); service_editor_tab_request(a)
            p:=await_state(t,a)
            if !testing.expect(t,p!=nil && p.result.writers==1 && len(p.rows)==2) { return }
            state_press(a,.DOWN); state_press(a,.RETURN)
            ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
            testing.expect(t,strings.has_suffix(a.source_location.file,"extra_test.odin") && len(a.source_history.entries)==1)
            testing.expect(t,map_test_text(a,"test_only",false))
        }
        a.include_tests=false; catalog_visibility_changed(a)
        for i in ([2]int{original+2,original+1}) {
            switch_editor_tab(a,i)
            p:=await_state(t,a)
            if !testing.expect(t,p!=nil && p.result.status==.Ready && p.result.writers==0) { return }
            ui.begin(&a.ui); state_explorer_ui(a,p,a.graph_workspace.x+420,720); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,"No direct writes found in this scope") && !map_test_text(a,"test_only",false))
            testing.expect(t,!a.source_view_content.available && a.source_location.file=="" && a.source_text=="")
            testing.expect(t,len(a.source_history.entries)==0 && a.source_document_buffer==nil && a.source_text_buffer==nil)
        }
        switch_editor_tab(a,original)
        testing.expect(t,a.source_view_content.file==file && a.source_text==source)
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
        if !testing.expect(t,restored!=nil && restored.paused && restored.key==State_Key{"main.odin","Row","value",0}) { return }
        testing.expect(t,restored.token=={} && a.source_location=={} && a.state_explorer.build==nil)
        restored.paused=false
        p=await_state(t,a)
        testing.expect(t,p.result.status==.Ready && p.result.writers==2)
        bad:=Workspace_Tab_State{mode=.Source,map_kind=.State,state_target=State_Key{"../out.odin","Row","value",0}}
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
        testing.expect(t,a.ui.focus_id!=0 && editor_shortcuts_available(a))
        // Shift+Tab from the result list reaches each filter in reverse order.
        ui.input_key_down(&a.ui,.SHIFT)
        for _ in 0..<5 {
            ui.begin(&a.ui,tab=true); state_test_panel(a); ui.end(&a.ui)
        }
        ui.input_key_up(&a.ui,.SHIFT)
        state_press(a,.SPACE)
        testing.expect(t,!p.filters.writes && len(p.rows)==0 && map_test_text(a,"Select an access type",false))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Address taken",true))
        testing.expect(t,p.filters.addresses && len(p.rows)==2 && p.visible_sites==1)
        state_press(a,.DOWN)
        testing.expect_value(t,p.selected,1)
        saved:=p.filters
        for _ in 0..<2 {
            testing.expect(t,memory_overview_click_text(a,state_test_panel,"Diagnostics",true))
            testing.expect(t,p.view==.Diagnostics && len(p.rows)==0)
        }
        testing.expect(t,!map_test_text(a,"Writes") && !map_test_text(a,"Include locals"))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Direct sites",true))
        testing.expect(t,p.view==.Direct && p.filters==saved && p.visible_sites==1 && p.selected==1)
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
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Diagnostics",true))
        if !testing.expect(t,len(p.rows)>=2 && p.rows[0].kind==.Candidate) { return }
        state_activate_row(a,p,0,false); service_editor_tab_request(a)
        testing.expect(t,a.source_location.file==file && a.source_view_target_line==6)
        testing.expect(t,a.state_explorer.queries==1 && a.state_explorer.builds==1)
    }
}
when ODIN_TEST {
    STATE_INPUT_SAMPLE :: `package probe
Row :: struct { value:int }
Other :: struct { value:int }
put :: proc(n:^int) {
    n^ = 42
}
relay :: proc(r:^Row) {
    q := r
    put(&q.value)
}
other :: proc(o:^Other) { put(&o.value) }
mix :: proc(a, b, c, d:^Row, n:int, callback:proc(^Row)) {
    a.value = n
    relay(b)
    _ = c.value
    callback(d)
}
forward :: proc(r:^Row) { test_only(r) }
`

    state_input_entry :: proc(a:^Editor,name:string) -> ^e.Catalog_Entry {
        return a.catalog.navigation.names[{a.catalog.root,name}]
    }

    state_test_inputs :: proc(a:^Editor) {
        if !panel(&a.ui,"Input test",{0,0,420,480}) { return }
        defer ui.end_window(&a.ui)
        state_input_controls(a,state_graph_procedure(a,&a.view.nodes[0]))
    }

    state_press :: proc(a:^Editor,key:ui.Key) {
        ui.input_key_down(&a.ui,key)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        ui.input_key_up(&a.ui,key)
        service_editor_tab_request(a)
    }

    @test
    state_input_alias_chains :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        source :: `package probe
Row :: struct { value:int }
Ptr :: ^Row
Alias :: Ptr
Slice :: []int
Values :: Slice
edit :: proc(arg:Alias, items:Values, copy:Row) {
    arg.value = items[0] + copy.value
}
`
        a,file:=state_fixture(t,source); defer switch_test_close(a)
        d:=state_input_entry(a,"edit")
        if !testing.expect(t,d!=nil) { return }
        source_symbol_pointer(a,7,strings.index(source,"arg:Alias"),"arg",true)
        testing.expect_value(t,a.state_explorer.menu.parameter,e.State_Parameter_Key{d,0})
        close_popup(a)
        testing.expect_value(t,state_source_input(a,file,strings.index(source,"items:Values")),e.State_Parameter_Key{d,1})
        testing.expect(t,state_source_input(a,file,strings.index(source,"copy:Row")).entry==nil)
        a.view_mode=.VisualCode; open_procedure_root(a,d)
        ui.begin(&a.ui); state_test_inputs(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"arg") && map_test_text(a,"items") && !map_test_text(a,"copy"))
        if !testing.expect(t,memory_overview_click_text(a,state_test_inputs,STATE_INPUT_ACTION,true)) { return }
        testing.expect(t,a.state_explorer.build==nil)
        service_editor_tab_request(a)
        p:=await_state(t,a)
        testing.expect(t,p!=nil && p.inputs.parameter!=nil && p.inputs.effect==.Direct)
    }

    @test
    state_input_wrapped_types :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        source :: `package probe
Row :: struct { value:int }
Alias :: #type ^Row
Nums :: #type []int
Wrapped :: (^Row)
Count :: #type int
Callback :: #type proc(p:^Row)
edit :: proc(arg:Alias, items:Nums, ptr:(^Row), nested:((Wrapped)), count:(Count), cb:Callback, copy:Row) {
    arg.value = items[0]
    items[0] += 1
    ptr.value = count
    nested.value = copy.value
}
`
        a,_:=state_fixture(t,source); defer switch_test_close(a)
        d:=state_input_entry(a,"edit")
        if !testing.expect(t,d!=nil && len(d.params)==7) { return }
        for param,i in d.params {
            offset:=strings.index(source,e.cat(param.name,":"))
            source_symbol_pointer(a,d.source.line,offset,param.name,true)
            expected:e.State_Parameter_Key
            if i<4 { expected={d,i} }
            testing.expectf(t,a.state_explorer.menu.parameter==expected,"Source eligibility for %s",param.name)
            close_popup(a)
        }
        a.view_mode=.VisualCode; open_procedure_root(a,d)
        ui.begin(&a.ui); state_test_inputs(a); ui.end(&a.ui)
        for param,i in d.params {
            testing.expectf(t,map_test_text(a,param.name)==(i<4),"Inspector eligibility for %s",param.name)
        }
        testing.expect(t,a.state_explorer.build==nil)
        if !testing.expect(t,memory_overview_click_text(a,state_test_inputs,STATE_INPUT_ACTION,true)) { return }
        service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p!=nil && p.inputs.parameter!=nil) { return }
        for i in 0..<4 {
            param,status:=e.state_parameter_query(p.inputs.index,{d,i})
            testing.expect(t,status==.Ready && param!=nil && param.effect==.Direct)
        }
    }

    @test
    state_input_imported_aliases_before_syntax :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t,"state-aliases")
        model:=e.join_path(root,"model")
        testing.expect(t,os.make_directory_all(model)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(model,"types.odin"),"package model\nPtr :: #type ^int\nRef :: Ptr\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"alias.odin"),"package probe\nimport m \"model\"\nAlias :: #type (m.Ref)\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package probe\nedit :: proc(p:Alias) { p^ = 3 }\n")==nil)
        config:=e.Config{}
        cache:=e.index_cache_path(root)
        _=e.build_catalog(root,&config,cache_path=cache)
        c:e.Catalog; syntax:e.Catalog_Syntax
        e.build_catalog_into(&c,root,&config,nil,cache,&syntax)
        d:=c.navigation.names[{c.root,"edit"}]
        if !testing.expect(t,c.syntax_pending && d!=nil && len(d.params)==1) { return }
        testing.expect(t,state_input_candidate(&c,d,d.params[0].type_name))
        testing.expect(t,c.syntax_pending && d.value==nil)
    }

    @test
    state_input_labels_navigation_and_idle :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,STATE_INPUT_SAMPLE); defer switch_test_close(a)
        relay:=state_input_entry(a,"relay"); mix:=state_input_entry(a,"mix")
        if !testing.expect(t,relay!=nil && mix!=nil) { return }
        testing.expect_value(t,state_source_input(a,file,strings.index(STATE_INPUT_SAMPLE,"r:^Row")),e.State_Parameter_Key{relay,0})
        a.view_mode=.VisualCode; open_procedure_root(a,relay)
        original:=a.tabs.active
        testing.expect(t,memory_overview_click_text(a,state_test_inputs,STATE_INPUT_ACTION,true))
        testing.expect(t,a.state_explorer.build==nil)
        service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expectf(t,p.inputs.parameter!=nil && p.inputs.parameter.effect==.Indirect && len(p.rows)==3,"Input error %s, rows %d",p.error,len(p.rows)) { return }
        testing.expect(t,p.rows[0].kind==.Alias && p.rows[1].kind==.Hop && p.rows[2].kind==.Hop)
        testing.expect_value(t,state_path_text(p.inputs.traces[.Indirect].path[:]),".value")
        ui.set_focus(&a.ui,0)
        for line,i in ([3]int{8,9,5}) {
            if i>0 { state_press(a,.DOWN) }
            state_press(a,.RETURN)
            testing.expect_value(t,a.source_view_target_line,line)
            testing.expect(t,state_page(a)==p && a.source_location.file==file)
        }
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Uses",true))
        testing.expect(t,p.inputs.uses && p.rows[0].kind==.Binding)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Through calls",true))
        testing.expect(t,!p.inputs.uses && len(p.rows)==3 && a.state_explorer.explanations==1)
        switch_editor_tab(a,original)
        open_procedure_root(a,mix)
        ui.begin(&a.ui); state_test_inputs(a); ui.end(&a.ui)
        for effect in e.State_Parameter_Effect { testing.expectf(t,map_test_text(a,state_effect_label(effect)),"Missing %v",effect) }
        testing.expect(t,!map_test_text(a,"n") && !map_test_text(a,"callback"))
        total:=a.state_explorer.badge_queries
        for _ in 0..<10 {
            service_state(a)
            ui.begin(&a.ui); state_test_inputs(a); ui.end(&a.ui)
        }
        testing.expect(t,total==a.state_explorer.badge_queries && a.state_explorer.queries==1 && a.state_explorer.builds==1)
        testing.expect(t,memory_overview_click_text(a,state_test_inputs,"Unknown",true))
        service_editor_tab_request(a)
        p=await_state(t,a)
        if !testing.expect(t,p.inputs.parameter!=nil && p.inputs.parameter.effect==.Unknown && len(p.rows)==1) { return }
        _,detail:=state_row_text(p,p.rows[0])
        testing.expect(t,strings.contains(detail,"Unresolved or unmodeled call") && state_row_source(p,p.rows[0]).line==16)
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==2 && a.cleanup_review.pending==nil && !a.cleanup_review.ready)
    }

    @test
    state_model_navigation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,`package probe
transfer :: proc(dst,src:[]int) {
    copy(dst,src)
}
`)
        defer switch_test_close(a)
        d:=state_input_entry(a,"transfer")
        state_request(a,{parameter={d,0}}); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p.inputs.effect==.Direct && len(p.rows)==1) { return }
        label,detail:=state_row_text(p,p.rows[0])
        testing.expect(t,strings.contains(label,"copy(dst,src)") && strings.has_suffix(detail,":3 · Write · builtin.copy"))
        state_activate_row(a,p,0,false); service_editor_tab_request(a)
        testing.expect(t,a.source_location.file==file && a.source_view_target_line==3)
        state_request(a,{parameter={d,1}}); service_editor_tab_request(a)
        p=await_state(t,a)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,p.inputs.effect==.Read_Only && map_test_text(a,"Read · builtin.copy",false))
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==2)
    }

    @test
    state_return_navigation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,`package probe
Row :: struct { value:int }
borrow :: proc(p:^Row) -> ^int {
    return &p.value
}
update :: proc(r:^Row) {
    q:=borrow(r)
    q^=3
}
`)
        defer switch_test_close(a)
        state_request(a,{parameter={state_input_entry(a,"update"),0}}); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p.inputs.effect==.Direct && len(p.rows)==3) { return }
        testing.expect(t,p.rows[0].kind==.Alias && p.rows[1].kind==.Returned && p.rows[2].kind==.Hop)
        label,detail:=state_row_text(p,p.rows[1])
        testing.expect(t,strings.contains(label,"return &p.value") && strings.contains(detail,"Returns alias · borrow"))
        for line,i in ([3]int{7,4,8}) {
            state_activate_row(a,p,i,false); service_editor_tab_request(a)
            testing.expect(t,a.source_location.file==file && a.source_view_target_line==line)
        }
        state_request(a,{parameter={state_input_entry(a,"borrow"),0}}); service_editor_tab_request(a)
        p=await_state(t,a)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,p.inputs.effect==.Read_Only && map_test_text(a,"Returns alias",false))
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==2)
    }

    @test
    state_input_partial_and_read_only :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,_:=state_fixture(t,STATE_INPUT_SAMPLE+"partial :: proc(a:^Row, cb:proc(^Row)) { a.value=1; cb(a) }\n")
        defer switch_test_close(a)
        state_request(a,{parameter={state_input_entry(a,"partial"),0}}); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p.inputs.parameter!=nil && p.inputs.effect==.Direct) { return }
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"Partial · Select Unknown",false))
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Unknown",true))
        testing.expect(t,p.inputs.effect==.Unknown && len(p.inputs.traces[.Unknown].hops)==1)
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"also has a known write",false))
        state_request(a,{parameter={state_input_entry(a,"mix"),2}}); service_editor_tab_request(a)
        p=await_state(t,a)
        if !testing.expect(t,p.inputs.parameter!=nil && p.inputs.effect==.Read_Only) { return }
        ui.begin(&a.ui); state_test_panel(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"Odin does not enforce",false) && !map_test_text(a,"Partial ·",false))
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==2)
    }

    @test
    state_field_call_witnesses_are_separate :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,STATE_INPUT_SAMPLE); defer switch_test_close(a)
        state_request(a,{file=file,offset=strings.index(STATE_INPUT_SAMPLE,"value:int")}); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p.result.writers==1 && p.visible_sites==1 && p.inputs.callers.status!=.Ready) { return }
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Through calls",true))
        if !testing.expect(t,p.view==.Calls && len(p.rows)==2 && p.result.writers==1 && p.visible_sites==0) { return }
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Through calls",true))
        testing.expect(t,p.view==.Calls && !map_test_text(a,"Reads") && !map_test_text(a,"Include locals"))
        for r in p.rows {
            testing.expect(t,r.kind==.Caller && p.inputs.callers.examples[r.index].hops[0].parameter.key.entry.name!="other")
        }
        state_activate_row(a,p,0,false); service_editor_tab_request(a)
        caller:=await_state(t,a)
        testing.expect(t,caller.inputs.parameter!=nil && caller.inputs.effect==.Indirect && a.state_explorer.builds==1)
        switch_editor_tab(a,a.tabs.active-1)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Diagnostics",true))
        testing.expect(t,p.view==.Diagnostics)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Direct sites",true))
        testing.expect(t,p.view==.Direct && p.visible_sites==1 && p.result.writers==1)
        testing.expect(t,memory_overview_click_text(a,state_test_panel,"Through calls",true))
        refresh_index(a)
        p=await_state(t,a)
        testing.expect(t,p.view==.Calls && p.inputs.callers.status==.Ready && len(p.rows)==2)
    }

    @test
    state_input_scope_refresh_restore :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,file:=state_fixture(t,STATE_INPUT_SAMPLE); defer switch_test_close(a)
        state_request(a,{parameter={state_input_entry(a,"forward"),0}}); service_editor_tab_request(a)
        p:=await_state(t,a)
        if !testing.expect(t,p.inputs.parameter!=nil && p.inputs.effect==.Unknown) { return }
        a.include_tests=true; catalog_visibility_changed(a)
        testing.expect(t,p.inputs.parameter==nil && p.result.status!=.Ready && len(p.rows)==0)
        p=await_state(t,a)
        testing.expect(t,p.inputs.effect==.Indirect && p.result.scope.include_tests)
        state_request(a,{parameter={state_input_entry(a,"relay"),0}}); service_editor_tab_request(a)
        p=await_state(t,a)
        readonly,_:=strings.replace_all(STATE_INPUT_SAMPLE,"n^ = 42","_ = n^")
        for value in ([3]bool{true,false,true}) {
            testing.expect(t,os.write_entire_file(file,readonly if value else STATE_INPUT_SAMPLE)==nil)
            refresh_index(a)
            testing.expect(t,p.inputs.parameter==nil && len(p.rows)==0 && a.state_explorer.build==nil)
            p=await_state(t,a)
            if !testing.expectf(t,p.inputs.parameter!=nil,"Refresh failed %s",p.error) { return }
            testing.expect_value(t,p.inputs.effect,e.State_Parameter_Effect.Read_Only if value else .Indirect)
            d:=state_input_entry(a,"relay")
            badges:=state_input_badges(a,d)
            if !testing.expect(t,len(badges)==1 && badges[0]==p.inputs.parameter) { return }
        }
        if !testing.expect_value(t,write_editor_workspace(a),"") { return }
        load_editor_workspace(a); _=restore_editor_workspace(a); service_state(a)
        saved:=state_page(a)
        if !testing.expect(t,saved!=nil && saved.paused && saved.key==State_Key{"main.odin","relay","r",1} && saved.inputs.parameter==nil && a.state_explorer.build==nil) { return }
        saved.paused=false
        p=await_state(t,a)
        testing.expect(t,p.inputs.effect==.Read_Only)
        changed,_:=strings.replace_all(STATE_INPUT_SAMPLE,"relay :: proc(r:","relay :: proc(flag:bool, r:")
        testing.expect(t,os.write_entire_file(file,changed)==nil)
        refresh_index(a)
        p=await_state(t,a)
        testing.expect(t,p.error!="" && p.inputs.parameter==nil && len(p.rows)==0)
    }
}
when ODIN_TEST {
    @test
    state_input_cached_cancel_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,_:=state_fixture(t,STATE_INPUT_SAMPLE); defer switch_test_close(a)
        invalidate_tab_catalogs(a)
        a.catalog=nil; e.destroy_job(a.index_job); a.index_job=nil; e.destroy_syntax_store(&a.syntax_store)
        refresh_index(a)
        for !e.job_done(a.index_job) { time.sleep(time.Millisecond) }
        service_index_job(a); service_state(a)
        if !testing.expect(t,a.catalog!=nil && a.catalog.syntax_pending && !a.index_job.full_syntax_requested) { return }
        d:=state_input_entry(a,"mix")
        a.view_mode=.VisualCode; open_procedure_root(a,d)
        original:=a.tabs.active
        ui.begin(&a.ui); state_test_inputs(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,STATE_INPUT_ACTION) && !a.index_job.full_syntax_requested && a.state_explorer.build==nil)
        state_request(a,{parameter={d,2}}); service_editor_tab_request(a)
        if !testing.expect(t,a.index_job.full_syntax_requested && a.state_explorer.builds==0) { return }
        p:=await_state(t,a)
        if !testing.expect(t,p.inputs.parameter!=nil && p.inputs.effect==.Read_Only) { return }
        a.catalog.syntax_stale=true
        testing.expect(t,state_input_badges(a,d)==nil)
        service_state(a)
        testing.expect(t,p.inputs.parameter==nil && len(p.rows)==0)
        a.catalog.syntax_stale=false
        a.include_dependencies=true; catalog_visibility_changed(a); service_state(a)
        testing.expect(t,state_input_badges(a,d)==nil)
        switch_editor_tab(a,original)
        for _ in 0..<4000 {
            service_state(a)
            if a.state_explorer.build!=nil && a.state_explorer.build.worker==nil { break }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,p.inputs.parameter==nil && a.state_explorer.queries==1)
        if !testing.expect(t,len(state_input_badges(a,d))==6) { return }
        testing.expect(t,state_input_badges(a,d)[2].effect==.Read_Only)
        switch_editor_tab(a,len(a.tabs.items)-1)
        p=await_state(t,a)
        testing.expect(t,p.result.scope.include_dependencies && p.inputs.effect==.Read_Only)
        a.include_tests=true; catalog_visibility_changed(a); service_state(a)
        close_editor_tab(a,a.tabs.active)
        testing.expect(t,state_input_badges(a,d)==nil)
        for _ in 0..<1000 {
            service_state(a)
            if a.state_explorer.build==nil { break }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,a.state_explorer.build==nil && a.cleanup_review.pending==nil)
        state_request(a,{parameter={d,2}}); service_editor_tab_request(a)
        testing.expect(t,a.state_explorer.build!=nil)
        root:=e.join_path(a.local_root,"next")
        testing.expect(t,os.make_directory_all(root)==nil && os.write_entire_file(e.join_path(root,"n.odin"),"package next\n")==nil)
        testing.expect(t,open_project_directory(a,root))
        testing.expect(t,a.state_explorer.build==nil && state_page(a)==nil && a.state_explorer.menu=={})
    }
}

when ODIN_TEST {
    @test
    state_field_opens_selected_store_even_with_direct_effect :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        source :: `package probe
Row :: struct { value:int, other:int }
write :: proc(r:^Row) {
    r.other = 0
    r.value = 1
    r.value += 2
}
update :: proc(r:^Row) {
    r.other = 3
    q := r
    write(q)
}
`
        a,file:=state_fixture(t,source); defer switch_test_close(a)
        state_request(a,{file=file,offset=strings.index(source,"value:int")}); service_editor_tab_request(a)
        p:=await_state(t,a)
        field_tab:=a.tabs.active
        state_select_view(p,.Calls)
        found:=p.inputs.callers
        if !testing.expect(t,found.inputs==1 && len(p.rows)==2 && p.result.writers==1) { return }
        _,first:=state_row_text(p,p.rows[0])
        _,second:=state_row_text(p,p.rows[1])
        testing.expect(t,strings.contains(first,"write:5:") && strings.contains(second,"write:6:"))
        state_select_view(p,.Direct); state_select_view(p,.Calls)
        testing.expect(t,&found.examples[0]==&p.inputs.callers.examples[0])
        state_press(a,.DOWN)
        state_press(a,.RETURN)
        opened:=await_state(t,a)
        if !testing.expect(t,opened!=p && opened.inputs.effect==.Indirect && opened.inputs.parameter.effect==.Direct) { return }
        trace:=&opened.inputs.traces[.Indirect]
        testing.expect(t,state_path_text(trace.path[:])==".value" && len(trace.hops)==2)
        testing.expect(t,&trace.hops[0]!=&found.examples[1].hops[0])
        close_editor_tab(a,field_tab)
        state_input_rows(a,opened,.Direct,false)
        testing.expect(t,state_path_text(opened.inputs.traces[.Direct].path[:])==".other")
        state_input_rows(a,opened,.Indirect,false)
        if !testing.expect(t,len(opened.rows)==3 && opened.rows[0].kind==.Alias) { return }
        testing.expect(t,state_row_source(opened,opened.rows[1]).line==11 && state_row_source(opened,opened.rows[2]).line==6)
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.explanations==2)
        a.include_tests=true; catalog_visibility_changed(a)
        testing.expect(t,len(trace.hops)==0 && opened.inputs.parameter==nil)
        opened=await_state(t,a)
        testing.expect(t,opened.inputs.effect==.Direct && opened.result.scope.include_tests)
    }
}
