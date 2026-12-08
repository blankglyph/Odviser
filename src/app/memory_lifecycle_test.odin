package main

import "core:mem"
import "core:fmt"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

lifecycle_test_details :: proc(a:^Editor) { memory_details_panel(a,{0,0,3200,900}) }
lifecycle_test_stacked :: proc(a:^Editor) { memory_details_panel(a,{0,0,900,900}) }
lifecycle_test_has_text :: proc(a:^Editor,needle:string) -> bool {
    for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && text.str==needle { return true } }
    return false
}
lifecycle_test_double_click :: proc(t:^testing.T,a:^Editor,draw:proc(a:^Editor),needle:string) {
    target:ui.Vec2
    ui.begin(&a.ui); draw(a); ui.end(&a.ui)
    for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && text.str==needle { target={text.pos[0]+4,text.pos[1]+4}; break } }
    if !testing.expectf(t,target.x!=0,"Could not find %s",needle) { return }
    ui.input_mouse_down(&a.ui,target.x,target.y,.LEFT,2); ui.input_mouse_up(&a.ui,target.x,target.y,.LEFT)
    ui.begin(&a.ui); draw(a); ui.end(&a.ui)
    service_editor_tab_request(a)
}

@test
memory_lifecycle_lays_out_procedures_and_opens_steps :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers")
    ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
    testing.expect(t,!lifecycle_test_has_text(a,"Lifecycle"))
    path_test_click(t,a,lifecycle_test_details,"freed   ·")
    path:=memory_selected_path(v,v.path_choice)
    layout:=memory_lifecycle_layout(path)
    if !testing.expect_value(t,len(path.steps),6) { return }
    testing.expect_value(t,len(layout.lanes),2)
    testing.expect_value(t,a.catalog.entries[layout.lanes[0]].name,"two_callers")
    testing.expect_value(t,a.catalog.entries[layout.lanes[1]].name,"remember")
    expected:=[6]int{0,1,1,0,0,0}
    for lane,i in layout.lane_of { testing.expect_value(t,lane,expected[i]) }
    testing.expect_value(t,path.stop,e.Memory_Evidence_Stop.Complete)

    // The band names each lane and ends with the stop reason.
    ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
    for needle in ([]string{"Lifecycle","two_callers","remember","1  Call argument","2  Allocation","6  Release","Individual release traced","Released"}) {
        testing.expectf(t,lifecycle_test_has_text(a,needle),"Missing %s",needle)
    }

    // A click selects the step for the Source evidence panel.
    path_test_click(t,a,lifecycle_test_details,"2  Allocation",true)
    testing.expect_value(t,v.path_step,1)
    testing.expect_value(t,v.site.text,`strings.clone("result")`)
    testing.expect_value(t,a.tabs.active,0)

    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    local:=report_test_workspace(t)
    a.settings_root=local
    testing.expect_value(t,load_memory_investigation_view(local),Memory_Investigation_View.Source)
    // A fresh preference opens the exact step in the full source file.
    lifecycle_test_double_click(t,a,lifecycle_test_details,"6  Release")
    if !testing.expect(t,a.view_mode==.Source && a.source_view_content.whole_file) { return }
    testing.expect_value(t,a.source_location,path.steps[5].site.source)
    testing.expect_value(t,a.source_view_target_line,path.steps[5].site.source.line)
    testing.expect_value(t,a.source_view_reveal_offset,path.steps[5].site.source.offset+1)
    source_tab:=a.tabs.active
    expect_file :: proc(t:^testing.T,a:^Editor) {
        selection:=current_view_selection(a)
        testing.expect(t,selection.kind==.Container && selection.container_kind==.File && selection.path==a.source_location.file)
        testing.expect(t,selection.entry_key=="" && selected_catalog_entry(a)==nil)
        testing.expect(t,!main_menu_enabled(a,.VisualCode) && !main_menu_enabled(a,.Relationships))
        switch_view_mode(a,.VisualCode)
        switch_view_mode(a,.Relationships)
        testing.expect(t,a.view_mode==.Source && a.source_view_content.whole_file)
    }
    expect_file(t,a)
    a.graph_workspace=a.canvas
    for label in ([2]string{"Visual Code","Relationships"}) {
        path_test_click(t,a,graph_header,label,true)
        testing.expect(t,a.view_mode==.Source && a.source_location==path.steps[5].site.source)
        for command in a.ui.commands {
            if text,ok:=command.variant.(ui.Command_Text); ok && text.str==label {
                testing.expect_value(t,text.color,a.ui.style.colors[.DISABLED_TEXT])
            }
        }
    }
    for step in ([3]int{4,3,2}) {
        path_test_click(t,a,path_test_graph,"Previous step",true)
        testing.expect(t,a.tabs.active==source_tab && a.view_mode==.Source)
        expect_file(t,a)
        testing.expect_value(t,a.source_location,path.steps[step].site.source)
    }
    for step in 3..=5 {
        path_test_click(t,a,path_test_graph,"Next step",true)
        testing.expect_value(t,a.source_location,path.steps[step].site.source)
    }
    path_test_click(t,a,path_test_graph,"Return to overview",true)
    testing.expect(t,cleanup_tab_active(a) && v.path_step==5)

    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    testing.expect(t,!source_link_smoke_text(a,"Open memory sites in"))
    main_menu_run(a,.Settings)
    path_test_click(t,a,proc(a:^Editor) { popup_ui(a,1440,920) },"Visual Code",true)
    testing.expect_value(t,load_memory_investigation_view(local),Memory_Investigation_View.VisualCode)
    close_popup(a)
    lifecycle_test_double_click(t,a,lifecycle_test_details,"6  Release")
    testing.expect(t,a.tabs.active!=source_tab)
    path_test_step(t,a,"two_callers","delete(freed)",.Release)

    // The graph tab lists the whole path; a click jumps to another step.
    ui.begin(&a.ui); path_test_graph(a); ui.end(&a.ui)
    testing.expect(t,lifecycle_test_has_text(a,"Ends  ·  Individual release traced"))
    path_test_click(t,a,path_test_graph,"1  Call argument  ·  line")
    path_test_step(t,a,"two_callers","remember()",.Argument)
    path_test_click(t,a,path_test_graph,"3  Return  ·  line")
    path_test_step(t,a,"remember",`return strings.clone("result")`,.Return)

    // A leak ends where no release was observed.
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"Warnings (")
    path_test_click(t,a,path_test_overview,"leaked   ·")
    leak:=memory_selected_path(v,v.path_choice)
    testing.expect_value(t,leak.steps[len(leak.steps)-1].kind,e.Memory_Evidence_Kind.Drop)
    ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
    testing.expect(t,lifecycle_test_has_text(a,memory_stop_title(leak.stop)))
    found:=false
    for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && strings.has_suffix(text.str,"Inferred drop") { found=true } }
    testing.expect(t,found)
}

@test
memory_lifecycle_keeps_the_clicked_detail_row_in_place :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers")
    row_y :: proc(a:^Editor,needle:string) -> i32 {
        for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && strings.contains(text.str,needle) { return text.pos[1] } }
        return -1
    }
    ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
    before:=row_y(a,"freed   ·")
    path_test_click(t,a,lifecycle_test_details,"freed   ·")
    ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
    testing.expect_value(t,row_y(a,"freed   ·"),before)
    testing.expect(t,row_y(a,"Lifecycle")>=0 && a.cleanup_review.lifecycle_offset==0)

    // A narrow panel stacks the diagram above the list.
    ui.begin(&a.ui); lifecycle_test_stacked(a); ui.end(&a.ui)
    testing.expect(t,a.cleanup_review.lifecycle_offset>0)
    testing.expect(t,row_y(a,"Lifecycle")<row_y(a,"freed   ·"))
}

@test
memory_lifecycle_folds_the_leading_call_chain :: proc(t:^testing.T) {
    step :: proc(kind:e.Memory_Evidence_Kind,entry:int) -> e.Memory_Evidence_Step { return {kind=kind,site={entry=entry}} }
    path:=e.Memory_Evidence{steps=make([dynamic]e.Memory_Evidence_Step,context.temp_allocator)}
    append(&path.steps,step(.Argument,0),step(.Argument,1),step(.Argument,2),step(.Argument,3),step(.Allocation,4),step(.Return,4),step(.Result,3))
    // Keep the call that enters the allocating procedure.
    testing.expect_value(t,memory_lifecycle_chain(path,-1),3)
    // Never fold the selected step, and leave short chains alone.
    testing.expect_value(t,memory_lifecycle_chain(path,5),3)
    testing.expect_value(t,memory_lifecycle_chain(path,2),2)
    testing.expect_value(t,memory_lifecycle_chain(path,1),0)
    layout:=memory_lifecycle_layout(path,3)
    testing.expect_value(t,len(layout.lanes),2) // procedures 3 and 4 only
    for i in 0..<4 { testing.expect_value(t,layout.lane_of[i],0); testing.expect_value(t,memory_lifecycle_column(layout,i),0 if i<3 else 1) }
    testing.expect_value(t,memory_lifecycle_column(layout,len(path.steps)),5)
    testing.expect_value(t,memory_lifecycle_chain(memory_lifecycle_test_short(),-1),0)
}
memory_lifecycle_test_short :: proc() -> e.Memory_Evidence {
    path:=e.Memory_Evidence{steps=make([dynamic]e.Memory_Evidence_Step,context.temp_allocator)}
    append(&path.steps,e.Memory_Evidence_Step{kind=.Argument},e.Memory_Evidence_Step{kind=.Allocation})
    return path
}

@test
memory_lifecycle_compares_release_store_and_drop_for_one_caller :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_lifecycle_branches"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map
    checked,summary:=0,false
    for allocation,ai in v.overview.allocations {
        for x,oi in allocation.outcomes {
            sel:=e.Memory_Evidence_Selection{.Outcome,ai,oi}
            path:=memory_selected_path(v,{true,sel})
            name:=a.catalog.entries[v.index.allocations[ai].site.entry].name
            if name=="many_visits" {
                visit:=e.memory_iteration_title(&v.index,v.index.allocations[ai].site)
                text:=memory_summary_visit(&v.index,path)
                if strings.contains(visit,"+") { summary=true; testing.expect(t,strings.contains(text,"Summarized loop visits")) }
                else { testing.expect_value(t,text,"") }
            }
            if x.call==0 || x.fate!=.Possibly_Released { continue }
            caller:=a.catalog.entries[v.index.call_sites[x.call].entry].name
            if caller!="choose" && caller!="discard" && caller!="early_return" { continue }
            checked+=1
            memory_map_pick(a,{kind=.Fate,fate=x.fate})
            memory_outcome_select(v,{ai,oi})
            testing.expect_value(t,path.release_reasons,bit_set[e.Memory_Release_Reason]{.Conditional})
            condition:="keep" if caller=="early_return" else "release_it"
            if !testing.expectf(t,path.branch.site.text==condition && path.branch.taken==(caller!="early_return"),"Wrong fork for %s: %v",caller,path.branch) { continue }
            v.compare_paths=false
            path_test_click(t,a,lifecycle_test_details,"Compare paths for this caller and allocator")
            ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,fmt.tprintf("First differing condition · %s",condition),false))
            path_test_click(t,a,lifecycle_test_details,"Inspect condition",true)
            testing.expect(t,v.has_site && v.site.source==path.branch.site.source && v.site.text==condition)
            path_test_click(t,a,lifecycle_test_details,"Follow other path",true)
            other:=memory_selected_path(v,v.path_choice)
            testing.expect(t,other.selection.kind==.Other_Branch && other.allocation==ai && other.call==x.call && other.allocator==x.allocator)
            testing.expect(t,other.branch.site.source==path.branch.site.source && other.branch.taken!=path.branch.taken)
            if !testing.expect(t,len(other.steps)>0) { continue }
            last:=other.steps[len(other.steps)-1]
            if caller!="discard" {
                testing.expect(t,other.fate==.Stored && last.kind==.Field_Store && strings.contains(last.site.text,"held"))
            } else { testing.expect(t,other.fate==.Unreleased && last.kind==.Drop && other.stop==.No_Release_Observed) }
            for step in other.steps { testing.expect(t,step.kind!=.Release && step.kind!=.Release_Attempt) }
            path_test_click(t,a,lifecycle_test_details,"Follow other path",true)
            testing.expect_value(t,v.path_choice.selection,sel)
        }
    }
    testing.expect_value(t,checked,3); testing.expect(t,summary)
}

@test
memory_lifecycle_explains_allocator_and_object_uncertainty :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for example in ([]struct {fixture,procedure:string,reason:e.Memory_Release_Reason,label:string}{
        {"tests/fixtures/memory_individual/project","stack_order",.Allocation_Order,"allocation order"},
        {"tests/fixtures/memory_receivers","runtime_index",.Object_Identity,"different object"},
    }) {
        a:=path_test_editor(example.fixture); defer path_test_close(a)
        v:=&a.cleanup_review; found:=false
        for allocation,ai in v.overview.allocations {
            if a.catalog.entries[v.index.allocations[ai].site.entry].name!=example.procedure { continue }
            for x,oi in allocation.outcomes {
                if x.fate!=.Possibly_Released { continue }
                path:=memory_selected_path(v,{true,{.Outcome,ai,oi}})
                testing.expectf(t,example.reason in path.release_reasons,"%s: %v, %v",example.procedure,path.stop,path.release_reasons)
                testing.expect(t,strings.contains(memory_release_detail(a,path),example.label))
                if example.reason==.Object_Identity { testing.expect(t,strings.contains(memory_trace_reason(path),"Ambiguous receiver")) }
                testing.expect(t,.Conditional not_in path.release_reasons && path.branch.site.source.file=="")
                found=true
            }
        }
        testing.expectf(t,found,"No example for %s",example.procedure)
    }
}

@test
memory_lifecycle_compares_existing_api_outcomes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_boundaries/project"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map
    for allocation,ai in v.overview.allocations {
        site:=v.index.allocations[ai].site
        if a.catalog.entries[site.entry].name!="font_owned_input" || site.label!="stream" { continue }
        for x,oi in allocation.outcomes {
            if x.fate!=.Transferred { continue }
            memory_map_pick(a,{kind=.Fate,fate=x.fate}); memory_outcome_select(v,{ai,oi})
            path_test_click(t,a,lifecycle_test_details,"Compare paths for this caller and allocator")
            ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,"API condition at",false) && map_test_text(a,"successful open",false))
            path_test_click(t,a,lifecycle_test_details,"Follow other path",true)
            alt:=memory_selected_path(v,v.path_choice)
            testing.expect(t,alt.selection.kind==.Outcome && alt.selection.outcome!=oi && alt.allocation==ai && alt.call==x.call && alt.allocator==x.allocator)
            testing.expect_value(t,alt.stop,e.Memory_Evidence_Stop.Opaque_Call)
            return
        }
    }
    testing.expect(t,false,"Expected the successful and failed font-open outcomes")
}

@test
memory_lifecycle_scrollbars_stay_stable_during_resize :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers")
    path_test_click(t,a,lifecycle_test_details,"freed   ·")
    if !testing.expect(t,a.cleanup_review.path_choice.valid) { return }

    ctx:=&a.ui
    ui.push_id(ctx,"Memory details")
    wrapper:=ui.get_container(ctx,"Lifecycle view")
    ui.push_id(ctx,"Lifecycle view")
    diagram:=ui.get_container(ctx,"Memory lifecycle")
    ui.pop_id(ctx); ui.pop_id(ctx)
    draw :: proc(a:^Editor,height:f32) {
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1400,height}); ui.end(&a.ui)
    }

    draw(a,321); draw(a,321)
    wrapper_scroll_frames:=0
    diagram_lost_horizontal,diagram_started_vertical,diagram_lost_vertical:=false,false,false
    for height:=320;height>=120-ui.SPLITTER_WIDTH;height-=1 {
        draw(a,f32(height))
        if wrapper.rect.w!=wrapper.body.w || wrapper.rect.h!=wrapper.body.h { wrapper_scroll_frames+=1 }
        if diagram.rect.h==diagram.body.h { diagram_lost_horizontal=true }
        if diagram.rect.w!=diagram.body.w { diagram_started_vertical=true }
        else if diagram_started_vertical { diagram_lost_vertical=true }
    }
    testing.expectf(t,wrapper_scroll_frames==0,"The layout wrapper drew scrollbars on %d resize frames",wrapper_scroll_frames)
    testing.expect(t,!diagram_lost_horizontal && diagram_started_vertical && !diagram_lost_vertical,
                   "The diagram retains horizontal overflow and adds vertical overflow once as it shrinks")
}
