package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

scope_test_check :: proc(t:^testing.T,a:^Editor,total,released,dropped,stored:int) {
    v:=&a.cleanup_review; m:=&v.map_model
    testing.expect_value(t,m.total,total)
    testing.expect_value(t,m.fates[.Released],released)
    testing.expect_value(t,m.fates[.Unreleased],dropped)
    testing.expect_value(t,m.fates[.Stored],stored)
    map_test_reconcile(t,a)
    for section in Overview_Section {
        memory_list_prepare(a,section)
        rows:=0
        for row in v.lists[section].rows { rows+=max(1,len(row.members)) }
        testing.expectf(t,rows==v.section_counts[section],"%v has %d rows, count %d",section,rows,v.section_counts[section])
    }
    for p in v.overview.procedures {
        for row in p.call_results {
            testing.expect_value(t,v.overview.allocations[row.allocation].outcomes[row.outcome_index],row.outcome)
        }
    }
    for warning in v.overview.warnings {
        if warning.kind==.Unreleased {
            testing.expect_value(t,v.overview.allocations[warning.allocation].outcomes[warning.outcome].fate,e.Memory_Fate.Unreleased)
        }
    }
}

@test
memory_scope_projection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_scope"); defer path_test_close(a)
    v:=&a.cleanup_review
    memory_scope_prepare(a)
    entries:map[string]int
    for entry in v.scope.graph.procedures { entries[a.catalog.entries[entry].name]=entry }
    scope_test_check(t,a,7,4,2,1)
    memory_scope_apply(a,{kind=.Entry,entry=entries["app"]})
    scope_test_check(t,a,1,1,0,0)
    testing.expect_value(t,v.section_counts[.Warnings],0)
    testing.expect_value(t,v.map_model.sites,1)
    testing.expect(t,strings.contains(memory_map_summary(&v.map_model),"1/1 (100%)"))
    testing.expect(t,v.scope.projection.reach.entries[entries["consume"]] && !v.scope.projection.reach.entries[entries["benchmark"]])
    memory_scope_apply(a,{kind=.Entry,entry=entries["benchmark"]})
    scope_test_check(t,a,1,0,1,0)
    testing.expect_value(t,v.section_counts[.Warnings],1)
    for g in v.overview.allocators { testing.expect_value(t,len(g.releases),0) }
    memory_scope_apply(a,{kind=.Entry,entry=entries["create"]})
    scope_test_check(t,a,2,1,1,0)
    testing.expect_value(t,v.map_model.instances,1)
    testing.expect(t,strings.contains(memory_map_summary(&v.map_model),"1/2 (50%)"))
    entry:=entries["create"]
    memory_scope_apply(a,{kind=.Package,entry=entry,package_path=a.catalog.entries[entry].package_path})
    scope_test_check(t,a,4,2,1,1)
    testing.expect_value(t,v.section_counts[.Owners],1)
    for p in v.overview.procedures { testing.expect_value(t,a.catalog.entries[p.entry].package_name,"shared") }
    entry=entries["app"]
    memory_scope_apply(a,{kind=.Package,entry=entry,package_path=a.catalog.entries[entry].package_path})
    scope_test_check(t,a,7,4,2,1)
    testing.expect_value(t,v.section_counts[.Owners],1)

    // An external origin and the transfer into the selected argument must
    // remain in the trace. Another call of consume has a different payload.
    app_calls:=v.scope.graph.calls[entries["app"]]
    if !testing.expect_value(t,len(app_calls),2) { return }
    for call in app_calls {
        memory_scope_apply(a,{kind=.Subtree,call=call})
        scope_test_check(t,a,1,1,0,0)
        if !testing.expect_value(t,len(v.overview.allocators[0].allocations),1) { return }
        steps:=memory_selected_path(v,{true,{.Outcome,v.overview.allocators[0].allocations[0],0}}).steps
        allocation,transfer,cleanup:=false,false,false
        for step in steps {
            if step.kind==.Allocation && step.site.entry==entries["create"] { allocation=true }
            if step.kind==.Argument && step.site.text=="shared.consume(document)" { transfer=true }
            if step.kind==.Release && step.site.entry==entries["consume"] { cleanup=true }
        }
        testing.expect(t,allocation && transfer && cleanup)
    }
    calls:=v.scope.graph.calls[entries["siblings"]]
    if !testing.expect_value(t,len(calls),2) { return }
    for call,i in calls {
        memory_scope_apply(a,{kind=.Subtree,call=call})
        scope_test_check(t,a,1,1-i,i,0)
    }
    memory_scope_apply(a,{kind=.Entry,entry=entries["publish"]})
    scope_test_check(t,a,1,0,0,1)
    testing.expect_value(t,v.section_counts[.Types],1)
    memory_scope_apply(a,{kind=.Entry,entry=entries["open_dispatch"]})
    scope_test_check(t,a,0,0,0,0)
    testing.expect_value(t,len(v.scope.projection.reach.uncertain),1)
    memory_scope_apply(a,{})
    scope_test_check(t,a,7,4,2,1)
}

scope_test_draw :: proc(a:^Editor) {
    if a.popup==.MemoryScope { ui.capture_root(&a.ui,ui.get_container(&a.ui,popup_title(a.popup))) }
    if a.cleanup_review.page==.Map { map_test_panel(a) }
    else { path_test_overview(a) }
    popup_ui(a,1400,800)
}

scope_test_dialog :: proc(a:^Editor) {
    ui.capture_root(&a.ui,ui.get_container(&a.ui,popup_title(.MemoryScope)))
    popup_ui(a,1400,800)
}

@test
memory_scope_picker :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_scope"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map
    path_test_click(t,a,scope_test_draw,"Scope · Whole project",true)
    testing.expect_value(t,a.popup,Popup.MemoryScope)
    dialog:=ui.get_container(&a.ui,popup_title(.MemoryScope)).rect
    testing.expect(t,dialog.w>560 && dialog.h>700,"The scope dialog has more room for results on a desktop window")
    testing.expect(t,map_test_text(a,"Memory scope") && map_test_text(a,"How to read the counts"),"Map stays visible behind the scope dialog")
    path_test_click(t,a,scope_test_draw,"Overview",true)
    testing.expect(t,a.popup==.MemoryScope && v.page==.Map,"The dialog captures clicks on the background tabs")
    path_test_click(t,a,scope_test_dialog,"roots.app",true)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect_value(t,v.map_model.total,1)
    path_test_click(t,a,map_test_panel,"Released",true)
    path_test_click(t,a,map_test_details,"shared.create   ·   store.odin")
    testing.expect(t,v.path_choice.valid)
    path_test_click(t,a,map_test_panel,"Overview",true)
    path_test_click(t,a,scope_test_draw,"Scope · Entry · roots.app",true)
    path_test_click(t,a,scope_test_dialog,"roots.benchmark",true)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect(t,!v.path_choice.valid && v.map_pick.kind==.None && v.item== -1)
    path_test_click(t,a,path_test_overview,"Warnings (1)",true)
    report:=build_memory_report(a,.Filtered)
    testing.expect_value(t,len(report.rows),1)
    testing.expect(t,strings.contains(report.analysis_scope,"benchmark"))
    path_test_click(t,a,scope_test_draw,"Scope · Entry")
    path_test_click(t,a,scope_test_dialog,"Package",true)
    path_test_click(t,a,scope_test_dialog,"shared · shared",true)
    testing.expect_value(t,v.map_model.total,4)
    path_test_click(t,a,scope_test_draw,"Scope · Package")
    path_test_click(t,a,scope_test_dialog,"Call subtree",true)
    path_test_click(t,a,scope_test_dialog,"Search by procedure, package, call or file",true)
    ui.input_text(&a.ui,"consume(document)")
    ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    path_test_click(t,a,scope_test_dialog,"shared.consume(document)",true)
    testing.expect_value(t,v.map_model.total,1)
    path_test_click(t,a,scope_test_draw,"Scope · Subtree")
    path_test_click(t,a,scope_test_dialog,"Whole project",true)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect_value(t,v.map_model.total,7)
    path_test_click(t,a,path_test_overview,"Uncertain reach (1)",true)
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"callback()",false) && map_test_text(a,"roots.open_dispatch",false))
}
