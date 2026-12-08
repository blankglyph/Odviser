package main

import "core:mem"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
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

// Run the editor's per-frame service until no build is left.
scope_test_settle :: proc(a:^Editor) {
    s:=&a.cleanup_review.scope
    for {
        service_memory_scope(a)
        if s.build==nil && !s.picker.applying { return }
        time.sleep(time.Millisecond)
    }
}
// The dialog stays open with its progress until the results are ready.
scope_test_show :: proc(t:^testing.T,a:^Editor) {
    path_test_click(t,a,scope_test_dialog,"Show this scope",true)
    ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    testing.expect(t,a.popup==.MemoryScope && map_test_text(a,"Cancel") && map_test_text(a,"Finding memory that enters this scope…"))
    scope_test_settle(a)
    testing.expect_value(t,a.popup,Popup.None)
}
scope_test_key :: proc(a:^Editor,key:ui.Key) {
    ui.input_key_down(&a.ui,key); ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui); ui.input_key_up(&a.ui,key)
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
    testing.expect(t,map_test_text(a,"Select a procedure to see what it includes"))
    path_test_click(t,a,scope_test_dialog,"Show this scope",true)
    testing.expect(t,a.popup==.MemoryScope && !v.scope.picker.applying,"Nothing is selected yet")
    path_test_click(t,a,scope_test_dialog,"roots.app",true)
    testing.expect(t,a.popup==.MemoryScope && v.map_model.total==7,"Selecting a row only previews it")
    testing.expect(t,map_test_text(a,"roots.app and everything it calls") && map_test_text(a,"Includes 3 of 11 procedures and 1 of 5 allocation sites"))
    scope_test_show(t,a)
    testing.expect_value(t,v.map_model.total,1)
    path_test_click(t,a,map_test_panel,"Released",true)
    path_test_click(t,a,map_test_details,"shared.create   ·   store.odin")
    testing.expect(t,v.path_choice.valid)
    path_test_click(t,a,map_test_panel,"Overview",true)
    path_test_click(t,a,scope_test_draw,"Scope · Entry · roots.app",true)
    ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Entry · roots.app") && map_test_text(a,"Show whole project") && !map_test_text(a,"Show this scope"),"The dialog opens on the scope in effect")
    path_test_click(t,a,scope_test_dialog,"roots.benchmark",true)
    scope_test_show(t,a)
    testing.expect(t,!v.path_choice.valid && v.map_pick.kind==.None && v.item== -1)
    path_test_click(t,a,path_test_overview,"Warnings (1)",true)
    report:=build_memory_report(a,.Filtered)
    testing.expect_value(t,len(report.rows),1)
    testing.expect(t,strings.contains(report.analysis_scope,"benchmark"))
    path_test_click(t,a,scope_test_draw,"Scope · Entry")
    path_test_click(t,a,scope_test_dialog,"Package",true)
    path_test_click(t,a,scope_test_dialog,"shared",true)
    testing.expect(t,map_test_text(a,"Procedures declared in shared · shared"))
    scope_test_show(t,a)
    testing.expect_value(t,v.map_model.total,4)
    path_test_click(t,a,scope_test_draw,"Scope · Package")
    path_test_click(t,a,scope_test_dialog,"Call subtree",true)
    path_test_click(t,a,scope_test_dialog,"Search calls by text, calling procedure or file",true)
    ui.input_text(&a.ui,"consume(document)")
    ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    path_test_click(t,a,scope_test_dialog,"shared.consume(document)",true)
    scope_test_show(t,a)
    testing.expect_value(t,v.map_model.total,1)
    path_test_click(t,a,scope_test_draw,"Scope · Subtree")
    path_test_click(t,a,scope_test_dialog,"Show whole project",true)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect_value(t,v.map_model.total,7)
    path_test_click(t,a,path_test_overview,"Uncertain reach (1)",true)
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"callback()",false) && map_test_text(a,"roots.open_dispatch",false))
}

@test
memory_scope_picker_ranks_and_searches :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_scope"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map; p:=&v.scope.picker
    ui.begin(&a.ui); scope_test_draw(a); ui.end(&a.ui)
    testing.expect(t,v.scope.ready && !p.prepared,"Drawing the Map does not prepare the dialog")
    path_test_click(t,a,scope_test_draw,"Scope · Whole project",true)
    // Seven procedures have no caller. The one reaching the most code is first.
    testing.expect(t,p.rows[0].heading==.Starts && p.rows[0].count==7)
    testing.expect_value(t,a.catalog.entries[p.rows[1].choice.entry].name,"app")
    for row in p.rows[1:8] { testing.expect(t,row.heading==.None && !p.called[row.choice.entry]) }
    // Every site the Map counts belongs to one procedure.
    testing.expect_value(t,p.site_total,v.map_model.sites)

    // The search field has focus. A literal match hides looser ones, and
    // scattered letters still find a name when nothing contains the text.
    type :: proc(a:^Editor,text:string) {
        text_set(&a.cleanup_review.scope.picker.search,""); ui.input_text(&a.ui,text)
        ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    }
    type(a,"CONSUME")
    testing.expect_value(t,len(p.rows),4)
    type(a,"rtsbnch")
    if !testing.expect_value(t,len(p.rows),2) { return }
    testing.expect_value(t,a.catalog.entries[p.rows[1].choice.entry].name,"benchmark")
    type(a,"zzz")
    testing.expect(t,len(p.rows)==0 && map_test_text(a,"No matches",false))

    // Enter selects the first match, then applies it.
    type(a,"benchmark")
    scope_test_key(a,.RETURN)
    testing.expect(t,p.pick==p.rows[1].choice && !p.applying && a.popup==.MemoryScope)
    scope_test_key(a,.RETURN)
    testing.expect(t,p.applying)
    scope_test_settle(a)
    testing.expect(t,a.popup==.None && strings.contains(memory_scope_label(a,v.scope.projection.reach.scope),"benchmark"))

    // A double-click selects with the first press and applies with the second.
    path_test_click(t,a,scope_test_draw,"Scope · Entry")
    ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    pos,found:=overview_layout_label(a,"roots.publish")
    if !testing.expect(t,found) { return }
    for clicks in u8(1)..=2 {
        testing.expect(t,!p.applying)
        ui.input_mouse_down(&a.ui,pos.x+4,pos.y+4,.LEFT,clicks); ui.input_mouse_up(&a.ui,pos.x+4,pos.y+4,.LEFT)
        ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    }
    testing.expect(t,p.applying)
    scope_test_settle(a)
    testing.expect(t,a.popup==.None && strings.contains(memory_scope_label(a,v.scope.projection.reach.scope),"publish"))
}

@test
memory_scope_build_can_be_cancelled_or_replaced :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_scope"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map; s:=&v.scope; p:=&s.picker
    start :: proc(t:^testing.T,a:^Editor,row:string) {
        path_test_click(t,a,scope_test_dialog,row,true)
        path_test_click(t,a,scope_test_dialog,"Show this scope",true)
        service_memory_scope(a)
        testing.expect(t,a.cleanup_review.scope.build!=nil)
    }
    unchanged :: proc(t:^testing.T,a:^Editor,popup:Popup) {
        scope_test_settle(a)
        testing.expect_value(t,a.popup,popup)
        testing.expect_value(t,a.cleanup_review.scope.projection.reach.scope.kind,e.Memory_Scope_Kind.Project)
        testing.expect_value(t,a.cleanup_review.map_model.total,7)
    }
    path_test_click(t,a,scope_test_draw,"Scope · Whole project",true)
    start(t,a,"roots.app")
    path_test_click(t,a,scope_test_dialog,"Cancel",true)
    testing.expect(t,!p.applying && s.build.stop)
    unchanged(t,a,.MemoryScope)

    // Show and Cancel share a position. A double-click on either counts once.
    press :: proc(a:^Editor,label:string,clicks:u8) {
        ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
        pos,_:=overview_layout_label(a,label)
        ui.input_mouse_down(&a.ui,pos.x+4,pos.y+4,.LEFT,clicks); ui.input_mouse_up(&a.ui,pos.x+4,pos.y+4,.LEFT)
        ui.begin(&a.ui); scope_test_dialog(a); ui.end(&a.ui)
    }
    press(a,"Show this scope",1); service_memory_scope(a)
    press(a,"Cancel",2)
    testing.expect(t,p.applying && s.build!=nil && !s.build.stop)
    press(a,"Cancel",1)
    press(a,"Show this scope",2)
    testing.expect(t,!p.applying)
    unchanged(t,a,.MemoryScope)

    // Previewing something else abandons the running build, even if its
    // worker has already finished.
    start(t,a,"roots.app")
    for !thread.is_done(s.build.worker) { time.sleep(time.Millisecond) }
    path_test_click(t,a,scope_test_dialog,"roots.benchmark",true)
    unchanged(t,a,.MemoryScope)

    // A new request waits for the cancelled worker and then replaces it.
    start(t,a,"roots.app")
    path_test_click(t,a,scope_test_dialog,"roots.benchmark",true)
    path_test_click(t,a,scope_test_dialog,"Show this scope",true)
    scope_test_settle(a)
    testing.expect(t,a.popup==.None && strings.contains(memory_scope_label(a,s.projection.reach.scope),"benchmark"))
    scope_test_check(t,a,1,0,1,0)
    memory_scope_apply(a,{})

    v.page=.Map
    path_test_click(t,a,scope_test_draw,"Scope · Whole project",true)
    start(t,a,"roots.app")
    close_popup(a)
    unchanged(t,a,.None)
    // Retiring the review also retires a running worker.
    path_test_click(t,a,scope_test_draw,"Scope · Whole project",true)
    start(t,a,"roots.siblings")
    clear_cleanup_review(v)
    testing.expect(t,!s.ready && s.build==nil)
}

@test
memory_scope_reuses_traced_paths :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_scope"); defer path_test_close(a)
    v:=&a.cleanup_review; s:=&v.scope
    memory_scope_prepare(a)
    testing.expect(t,s.traces.rows==nil,"Nothing is traced for the whole project")
    Result :: struct { total,sites,warnings,context_sites:int, fates:[e.Memory_Fate]int }
    first:map[int]Result; steps:=0
    for pass in 0..<2 {
        for entry in s.graph.procedures {
            memory_scope_apply(a,{kind=.Entry,entry=entry})
            m:=&v.map_model
            result:=Result{m.total,m.sites,len(v.overview.warnings),len(s.projection.context_sites),m.fates}
            if pass==0 { first[entry]=result }
            else { testing.expect_value(t,result,first[entry]) }
        }
        if pass==0 { steps=len(s.traces.steps); testing.expect(t,steps>0) }
        else { testing.expect_value(t,len(s.traces.steps),steps) }
    }
    traced:=0
    for row in s.traces.rows { if row.ready { traced+=1 } }
    testing.expect(t,traced==len(s.traces.rows) && traced==7,"Each outcome belongs to some entry procedure and is traced once")
}
