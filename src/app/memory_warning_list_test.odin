package main

import "core:mem"
import "core:testing"
import ui "../ui"

// Every warning of a section belongs to exactly one row, rows only merge
// findings of one kind at one statement, and kind groups follow severity.
warning_list_check :: proc(t:^testing.T,a:^Editor,section:Overview_Section) -> (rows,merged:int) {
    v:=&a.cleanup_review
    memory_list_prepare(a,section); list:=&v.lists[section]
    owner:=make(map[int]int,context.temp_allocator)
    for r,i in list.rows {
        testing.expect(t,len(r.members)>0 && r.members[0]==r.item)
        first:=v.overview.warnings[r.item]
        for m in r.members {
            testing.expectf(t,m not_in owner,"warning %d is on two rows",m); owner[m]=i
            w:=v.overview.warnings[m]
            testing.expect(t,w.kind==first.kind && w.site.entry==first.site.entry && w.site.source==first.site.source)
        }
        if len(r.members)>1 { merged+=1 }
    }
    for w,i in v.overview.warnings { if memory_warning_section(w.kind)==section { testing.expectf(t,i in owner,"warning %d has no row",i) } }
    list.filter.group=.Kind; list.filtered=false; memory_list_project(list)
    for k in 1..<len(list.hits) { testing.expect(t,list.rows[list.hits[k-1].row].rank<=list.rows[list.hits[k].row].rank) }
    return len(list.rows),merged
}

@test
memory_warning_list_merges_loop_visits_and_orders_by_severity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    merged_any:=false
    for fixture in ([]string{"tests/fixtures/memory_loops","tests/fixtures/memory_overview","tests/fixtures/memory_individual/project"}) {
        a:=path_test_editor(fixture)
        for section in ([2]Overview_Section{.Warnings,.Notes}) {
            _,merged:=warning_list_check(t,a,section)
            if merged>0 { merged_any=true }
        }
        path_test_close(a)
    }
    testing.expect(t,merged_any) // at least one fixture repeats a finding across loop visits
}

@test
memory_warning_list_filters_by_how_far_evidence_reaches :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
    v:=&a.cleanup_review; list:=&v.lists[.Warnings]; f:=&list.filter
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    testing.expect(t,!list.confirmed && !list.traced)
    total:=list.count
    counts:[Memory_Trace_Filter]int
    for trace in ([2]Memory_Trace_Filter{.Complete,.Incomplete}) {
        path_test_click(t,a,path_test_overview,memory_trace_names[trace],true)
        testing.expect(t,f.trace==trace && list.traced)
        for h in list.hits {
            r:=list.rows[h.row]
            testing.expect_value(t,r.trace,trace)
            path:=memory_selected_path(v,{true,{.Warning,r.item,0}})
            complete:=path.stop==.Complete || path.stop==.No_Release_Observed || path.stop==.Allocator_Managed
            testing.expect_value(t,complete,trace==.Complete)
        }
        counts[trace]=list.count
    }
    testing.expect_value(t,counts[.Complete]+counts[.Incomplete],total)
    path_test_click(t,a,path_test_overview,"Any trace",true)
    testing.expect(t,f.trace==.All && list.count==total)
}
