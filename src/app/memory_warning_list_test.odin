package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import ui "../ui"

// Every warning of a section belongs to exactly one row, rows only merge
// findings of one kind at one statement line, and kind groups follow severity.
// No two rows read the same. A row that merges several distinct paths offers
// each of them once, under its own label.
warning_list_check :: proc(t:^testing.T,a:^Editor,section:Overview_Section) -> (rows,merged:int) {
    v:=&a.cleanup_review
    memory_list_prepare(a,section); list:=&v.lists[section]
    owner:=make(map[int]int,context.temp_allocator)
    shown:=make(map[string]int,context.temp_allocator)
    for r,i in list.rows {
        testing.expect(t,len(r.members)>0 && r.members[0]==r.item)
        first:=v.overview.warnings[r.item]
        for m in r.members {
            testing.expectf(t,m not_in owner,"warning %d is on two rows",m); owner[m]=i
            w:=v.overview.warnings[m]
            testing.expect(t,w.kind==first.kind && w.site.entry==first.site.entry &&
                w.site.source.file==first.site.source.file && w.site.source.line==first.site.source.line)
        }
        text:=strings.concatenate({r.title,"\x00",r.detail},context.temp_allocator)
        if at,seen:=shown[text]; seen { testing.expectf(t,false,"rows %d and %d both read %q · %q",at,i,r.title,r.detail) }
        shown[text]=i
        if len(r.members)>1 { merged+=1 }
        testing.expect(t,len(r.paths)!=1)
        if len(r.paths)==0 { continue }
        covered:=make(map[int]bool,context.temp_allocator)
        labels:=make(map[string]bool,context.temp_allocator)
        for p in r.paths {
            testing.expect(t,len(p.members)>0 && p.members[0]==p.item)
            for m in p.members {
                testing.expectf(t,memory_row_has(r,m) && m not_in covered,"path member %d",m); covered[m]=true
            }
            label:=strings.concatenate({p.title,"\x00",p.detail},context.temp_allocator)
            testing.expectf(t,label not_in labels,"two paths read %q · %q",p.title,p.detail); labels[label]=true
        }
        testing.expect_value(t,len(covered),len(r.members))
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
    for fixture in ([]string{"tests/fixtures/memory_loops","tests/fixtures/memory_overview","tests/fixtures/memory_individual/project",
                             "tests/fixtures/memory_order","tests/fixtures/memory_release","tests/fixtures/memory_warning_paths"}) {
        a:=path_test_editor(fixture)
        for section in ([2]Overview_Section{.Warnings,.Notes}) {
            _,merged:=warning_list_check(t,a,section)
            if merged>0 { merged_any=true }
        }
        path_test_close(a)
    }
    testing.expect(t,merged_any) // at least one fixture repeats a finding across loop visits
}

// Two reads on one line, reached through two callers, are one finding with
// four paths. Choosing a path in the details selects its own evidence.
@test
memory_warning_list_offers_each_path_to_one_statement :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_warning_paths"); defer path_test_close(a)
    v:=&a.cleanup_review
    memory_list_prepare(a,.Warnings); list:=&v.lists[.Warnings]
    found:=-1
    for r,i in list.rows {
        w:=v.overview.warnings[r.item]
        if w.kind!=.Use_After_Free || w.site.text!="record.pair" { continue }
        testing.expectf(t,found<0,"record.pair has rows %d and %d",found,i); found=i
    }
    if !testing.expect(t,found>=0) { return }
    r:=list.rows[found]
    testing.expect_value(t,len(r.paths),4)
    testing.expect(t,strings.contains(r.detail,"4 paths"))
    columns,callers:=0,0
    for p in r.paths {
        if strings.contains(p.title,"Column") { columns+=1 }
        if strings.contains(p.detail,"via run:") { callers+=1 }
    }
    testing.expect_value(t,columns,4); testing.expect_value(t,callers,4)

    v.overview_section=.Warnings
    memory_list_choose(v,r,"")
    path_test_click(t,a,path_test_details,"Paths (4)")
    last:=r.paths[len(r.paths)-1]
    path_test_click(t,a,path_test_details,last.title,true)
    testing.expect_value(t,v.item,last.item)
    testing.expect(t,v.path_choice.valid && v.path_choice.selection.index==last.item)
}

// The counter uses the tab's unit. Unfiltered it reads every finding, even
// when rows merge several, and it names how many rows show them.
@test
memory_warning_list_counter_uses_the_tab_unit :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_warning_paths"); defer path_test_close(a)
    v:=&a.cleanup_review; v.overview_section=.Warnings
    list:=&v.lists[.Warnings]
    counter :: proc(a:^Editor) -> string {
        ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
        for command in a.ui.commands {
            if label,ok:=command.variant.(ui.Command_Text); ok && strings.contains(label.str," findings · ") { return label.str }
        }
        return ""
    }
    total:=v.section_counts[.Warnings]
    testing.expect(t,total>len(list.rows) || len(list.rows)==0)
    text:=counter(a)
    testing.expect_value(t,list.matched,total)
    testing.expect_value(t,text,fmt.tprintf("%d / %d findings · %d rows",total,total,len(list.rows)))
    search:="record.label"; copy(list.filter.bytes[:],search); list.filter.length=len(search)
    text=counter(a)
    testing.expect_value(t,list.count,1)
    testing.expect_value(t,text,fmt.tprintf("%d / %d findings · 1 row",list.matched,total))
    testing.expect(t,list.matched>1 && list.matched<total)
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
