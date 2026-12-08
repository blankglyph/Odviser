package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

@test
memory_stop_sources :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_stops"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map
    testing.expect_value(t,len(v.overview.allocations),3)
    for allocation,ai in v.overview.allocations {
        name:=a.catalog.entries[v.index.allocations[ai].site.entry].name
        if !testing.expect_value(t,len(allocation.outcomes),1) { continue }
        x:=allocation.outcomes[0]
        memory_map_pick(a,{kind=.Fate,fate=x.fate})
        memory_outcome_select(v,{ai,0})
        path:=memory_selected_path(v,v.path_choice)
        if !testing.expect(t,len(path.steps)>0) { continue }
        last:=path.steps[len(path.steps)-1]
        ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
        if name=="save" {
            testing.expect(t,path.stop==.Complete && last.kind==.Release && !path.branch.taken)
            testing.expect(t,map_test_text(a,"Shown branch only · success = false",false))
            testing.expect(t,!map_test_text(a,"Store traced",false))
            testing.expect(t,e.Memory_Evidence_Selection{.Other_Branch,ai,0} not_in v.paths)
            path_test_click(t,a,lifecycle_test_details,"Compare paths for this caller and allocator")
            ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,"Other (true) · Store traced",false))
            path_test_click(t,a,lifecycle_test_details,"Follow other path",true)
            alt:=memory_selected_path(v,v.path_choice)
            testing.expect(t,alt.fate==.Stored && alt.branch.taken && alt.stop==.Complete)
            for step in alt.steps { testing.expect(t,step.kind!=.Release && step.kind!=.Release_Attempt) }
            v.compare_paths=false
            ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,"Shown branch only · success = true",false))
            testing.expect(t,!map_test_text(a,"Release on this branch",false))
            entry:=&a.catalog.entries[last.site.entry]
            for focus in ([]^e.Memory_Evidence{&path,&alt}) {
                trace:=e.memory_trace(nil,entry,nil,a.catalog,lookup=&v.lookup,focus=focus)
                branch:=false
                for step in trace.steps { if step.branch { branch=true; testing.expect_value(t,step.take_then,focus.branch.taken) } }
                testing.expect(t,branch && trace.has_branch)
            }
            limited:=e.memory_evidence(&v.lookup,path.selection,1)
            testing.expect(t,limited.stop==.Search_Limit && strings.contains(limited.stop_reason,"budget"))
            testing.expect(t,len(limited.steps)>0)
            model:=e.memory_lane_model(&v.lookup,a.catalog,last.site.entry,&limited)
            testing.expect(t,!model.limited,"A focused limit must not set the background limit")
            // Force background truncation without changing the selected witness.
            original:=v.overview.allocations[ai].outcomes
            defer v.overview.allocations[ai].outcomes=original
            many:=make([dynamic]e.Memory_Outcome,e.MEMORY_LANE_OUTCOME_LIMIT+1)
            for &item in many { item=x }
            v.overview.allocations[ai].outcomes=many
            drawer:=e.memory_trace(nil,entry,nil,a.catalog,lookup=&v.lookup,focus=&path)
            testing.expect(t,strings.contains(drawer.message,"background search limited"))
            testing.expect(t,!strings.contains(drawer.message,"Lifecycle"))
            testing.expect(t,memory_selected_path(v,{true,path.selection}).stop==.Complete)
            continue
        }
        reason:="Foreign procedure · unknown effects on memory" if name=="forward" else "Caller-supplied procedure has no identified target"
        call:="bridge.submit(payload)" if name=="forward" else "callback(input)"
        testing.expect(t,path.stop==.Opaque_Call && last.kind==.Opaque_Call)
        testing.expect_value(t,last.site.text,call)
        testing.expect_value(t,memory_trace_reason(path),reason)
        testing.expect(t,map_test_text(a,reason,false))
        testing.expect(t,memory_overview_click_text(a,lifecycle_test_details,"Last supported step ·",false))
        testing.expect(t,a.tabs.request.memory_destination==.Source && a.tabs.request.definition.source==last.site.source)
        a.tabs.request={}
        b:=Memory_Report_Builder{a=a}
        _=report_path(&b,path.selection)
        p:=b.paths[0]
        testing.expect(t,p.uncertainty==reason && p.last_supported_site>0 && p.last_supported_site==p.steps[len(p.steps)-1].site)
    }
}

