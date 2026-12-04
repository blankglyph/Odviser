package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import e "../engine"
import ui "../ui"
import "core:testing"

@test
memory_finding_review_controls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    filter_test_type(t,a,"Search warnings","two_callers")
    path_test_click(t,a,path_test_overview,"leaked   ·")
    review:=&a.cleanup_review.reviews
    path_test_click(t,a,path_test_details,"Review finding",true)
    path_test_click(t,a,path_test_details,"Reason for accepting this finding",true)
    ui.input_text(&a.ui,"Example draft reason")
    ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
    testing.expect_value(t,text_get(&a.review_draft.reason),"Example draft reason")

    path_test_click(t,a,path_test_details,"Close review",true)
    testing.expect(t,!review.editor_open && source_link_smoke_text(a,"Review finding"))
    testing.expect(t,!source_link_smoke_text(a,"Example draft reason"))

    path_test_click(t,a,path_test_details,"Review finding",true)
    testing.expect(t,review.editor_open && source_link_smoke_text(a,"Example draft reason"))
    testing.expect(t,source_link_smoke_text(a,"Close review"))
    path_test_click(t,a,path_test_overview,"Review and export")
}

report_test_workspace :: proc(t:^testing.T)->string {
    return test_project_path(t)
}
// Copy tracked fixtures before any test writes project metadata.
copy_test_project :: proc(src,destination:string) {
    if os.is_directory(destination) { return }
    if os.make_directory_all(destination)!=nil { panic("Cannot create the test project") }
    entries,err:=os.read_all_directory_by_path(src,context.temp_allocator)
    if err!=nil { panic("Cannot read the test project") }
    for entry in entries {
        target:=e.join_path(destination,entry.name)
        if entry.type==.Directory && entry.name!=".odviser" {
            copy_test_project(entry.fullpath,target)
        } else if strings.has_suffix(entry.name,".odin") && os.copy_file(target,entry.fullpath)!=nil {
            panic("Cannot copy the test source")
        }
    }
}
report_test_open :: proc(src,project:string)->^Editor {
    copy_test_project(src,project)
    a:=path_test_editor(project); a.local_root=e.absolute_path("."); a.explore_only=true
    a.project.config.odin_root=ODIN_ROOT
    return a
}

report_test_close :: proc(a:^Editor) {
    path_test_close(a); delete(a.status_owned,runtime.heap_allocator())
}
report_test_text :: proc(t:^testing.T,path:string)->string {
    data,err:=os.read_entire_file(path,context.allocator); testing.expect(t,err==nil)
    return string(data)
}
report_test_json :: proc(t:^testing.T,path:string)->Memory_Report {
    out:Memory_Report; err:=json.unmarshal(transmute([]u8)report_test_text(t,path),&out)
    testing.expectf(t,err==nil,"Invalid exported JSON: %v",err); return out
}
report_test_select :: proc(t:^testing.T,a:^Editor) {
    filter_test_type(t,a,"Search warnings","two_callers")
    path_test_click(t,a,path_test_overview,"leaked   ·")
}
report_test_accept :: proc(t:^testing.T,a:^Editor,reason:string) {
    path_test_click(t,a,path_test_details,"Review finding")
    path_test_click(t,a,path_test_details,"Reason for accepting this finding")
    ui.input_text(&a.ui,reason)
    ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
    path_test_click(t,a,path_test_details,"Mark intentional",true)
    d,ok:=memory_disposition(a,a.cleanup_review.item)
    testing.expectf(t,ok && d.reason==reason,"Review state %v, reason %q, status %s",ok,d.reason,a.status)
}
@test
memory_dispositions_survive_shifts_and_invalidate_changed_evidence :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=report_test_workspace(t); src:=e.join_path(base,"source")
    testing.expect(t,os.make_directory_all(src)==nil)
    file:=e.join_path(src,"calls.odin"); original:=report_test_text(t,"tests/fixtures/memory_call_fates/calls.odin")
    testing.expect(t,os.write_entire_file(file,original)==nil)
    key:string; line:int
    {
        a:=report_test_open(src,src); defer report_test_close(a)
        report_test_select(t,a); v:=&a.cleanup_review
        testing.expect(t,!memory_save_disposition(a,v.item,"  ",true))
        testing.expect(t,!os.exists(e.join_path(e.metadata_dir(src),"memory-reviews")))
        report_test_accept(t,a,"Lifetime is owned by the host until shutdown.")
        record,_:=memory_disposition(a,v.item); key=strings.clone(record.fingerprint); line=record.original_line
        path_test_click(t,a,path_test_overview,"Intentional only",true)
        testing.expect(t,v.lists[.Warnings].filter.intentional_only)
        testing.expect_value(t,v.lists[.Warnings].count,1)
        testing.expect(t,os.is_directory(e.join_path(e.metadata_dir(src),"memory-reviews")))
    }
    shifted,_:=strings.replace_all(original,"    leaked :=","    // an ordinary source shift\n\n    leaked :=")
    shifted=e.cat("// shifted file header\n",shifted)
    testing.expect(t,os.write_entire_file(file,shifted)==nil)
    {
        a:=report_test_open(src,src); defer report_test_close(a)
        report_test_select(t,a); v:=&a.cleanup_review; d,ok:=memory_disposition(a,v.item)
        testing.expect(t,ok && d.fingerprint==key && v.site.source.line>line)
        path_test_click(t,a,path_test_overview,"Review and export")
        path_test_click(t,a,path_test_overview,"Saved intentional findings (1)")
        path_test_click(t,a,path_test_overview,"Inspect intentional finding")
        testing.expect(t,v.path_choice.valid && memory_review_key(a,v.item)==key)
    }
    // The warning and its caller still have the same spelling. Change the
    // allocation in the callee, leaving the reported statement untouched.
    changed,_:=strings.replace_all(shifted,"\"result\"","\"other storage\"")
    testing.expect(t,os.write_entire_file(file,changed)==nil)
    {
        a:=report_test_open(src,src); defer report_test_close(a); report_test_select(t,a)
        v:=&a.cleanup_review; _,accepted:=memory_disposition(a,v.item)
        testing.expect(t,!accepted && memory_review_key(a,v.item)!=key)
        path_test_click(t,a,path_test_overview,"Review and export")
        path_test_click(t,a,path_test_overview,"Saved intentional findings (1)")
        path_test_click(t,a,path_test_overview,"Previous review · no exact current match")
        snapshot:=build_memory_report(a,.Overview)
        testing.expect(t,len(snapshot.previous_reviews)==1 && snapshot.previous_reviews[0].fingerprint==key)
        testing.expect(t,os.is_directory(e.join_path(e.metadata_dir(src),"memory-reviews")))
    }
}
@test
memory_exports_match_filtered_rows_and_selected_graph_path :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    workspace:=report_test_workspace(t)
    a:=report_test_open("tests/fixtures/memory_call_fates",workspace); defer report_test_close(a)
    report_test_select(t,a); report_test_accept(t,a,"Deliberate retention for the fixture.")
    path_test_click(t,a,path_test_inspector,"Open procedure"); path_test_step(t,a,"two_callers","remember()",.Result)
    tab:=a.tabs.items[a.tabs.active].path; v:=&a.cleanup_review; witness:=memory_selected_path(v,tab.choice)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"Review and export")
    path_test_click(t,a,path_test_overview,"Export JSON")
    path_test_click(t,a,path_test_overview,"Export Markdown")
    dir:=e.metadata_dir(workspace); md:=report_test_text(t,e.join_path(dir,"memory-filtered.md"))
    report:=report_test_json(t,e.join_path(dir,"memory-filtered.json"))
    if !testing.expect(t,len(report.rows)==1 && len(report.paths)==1) { return }
    row:=report.rows[0]; p:=report.paths[0]
    testing.expect(t,row.disposition=="Intentional" && strings.contains(md,row.reason) && strings.contains(md,row.fingerprint))
    testing.expect(t,report.scope==.Filtered && report.search=="two_callers" && report.target==memory_report_target(a))
    testing.expect(t,p.query==tab.choice.selection && p.allocation_id==witness.allocation && p.caller_id==witness.call && p.allocator_id==witness.allocator)
    testing.expect(t,p.result_binding=="leaked" && !p.outcome_limited && !p.ordering_limited && strings.contains(md,"Caller result · leaked"))
    testing.expect(t,p.stop==fmt.tprintf("%v",witness.stop) && p.possible==witness.possible && report.limits.evidence_work_budget==e.MEMORY_EVIDENCE_WORK_LIMIT)
    if !testing.expect_value(t,len(p.steps),len(witness.steps)) { return }
    for step,i in witness.steps {
        actual:=p.steps[i]; site:=report.sites[actual.site-1]
        testing.expect(t,actual.kind==memory_step_name(step.kind) && site.line==step.site.source.line && site.offset==step.site.source.offset)
        testing.expect_value(t,site.expression,step.site.text)
        testing.expect(t,strings.contains(md,site.expression) && strings.contains(md,actual.kind) && actual.kind!="Release")
    }
    path_test_click(t,a,path_test_overview,"Selected evidence")
    path_test_click(t,a,path_test_overview,"Export JSON")
    selected:=report_test_json(t,e.join_path(dir,"memory-selected.json"))
    testing.expect(t,selected.selected_step==tab.step && selected.paths[0].query==p.query)
    path_test_click(t,a,path_test_overview,"Whole overview")
    path_test_click(t,a,path_test_overview,"Export JSON")
    all:=report_test_json(t,e.join_path(dir,"memory-overview.json"))
    expected:=0; for count in v.section_counts { expected+=count }
    testing.expect_value(t,len(all.rows),expected)
    found_sibling,other_allocator:=false,false
    for other in all.paths {
        if other.allocation_id==p.allocation_id && other.caller_id!=p.caller_id {
            for step in other.steps { if step.kind=="Release" && strings.contains(all.sites[step.site-1].expression,"delete(freed)") { found_sibling=true } }
        }
        if other.allocator_id>=0 && other.allocator_id!=p.allocator_id { other_allocator=true }
    }
    testing.expect(t,found_sibling && other_allocator && all.scope==.Overview)
    path_test_click(t,a,path_test_overview,"Return to list")
    path_test_click(t,a,path_test_details,"Review finding"); path_test_click(t,a,path_test_details,"Reopen finding")
    reloaded:=report_test_open(a.root,workspace); defer report_test_close(reloaded)
    report_test_select(t,reloaded); _,still_accepted:=memory_disposition(reloaded,reloaded.cleanup_review.item)
    testing.expect(t,!still_accepted)
}


@test
memory_exports_keep_conditions_uncertainty_and_empty_filters :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=report_test_open("tests/fixtures/memory_baseline",report_test_workspace(t)); defer report_test_close(a)
    filter_test_type(t,a,"Search warnings","runtime_choice")
    path_test_click(t,a,path_test_overview,"Possible",true)
    v:=&a.cleanup_review; report:=build_memory_report(a,.Filtered)
    if !testing.expect(t,len(report.rows)>0 && report.level==.Possible && len(report.rows)==v.lists[.Warnings].count) { return }
    checked:=false
    for row in report.rows {
        if row.kind!="Use after free" { continue }
        witness:=memory_selected_path(v,{true,{.Warning,row.item,0}})
        p:=report.paths[row.paths[0]-1]
        testing.expect(t,p.possible && p.possible==witness.possible && row.level=="Possible hazard")
        for step in p.steps {
            site:=report.sites[step.site-1]
            if step.kind=="Release" && site.condition=="flag" { checked=true }
        }
    }
    testing.expect(t,checked)
    path_test_click(t,a,path_test_overview,"Clear",true)
    filter_test_type(t,a,"Search warnings","no_such_matching_source")
    empty:=build_memory_report(a,.Filtered); testing.expect(t,len(empty.rows)==0 && len(empty.paths)==0)
}
@test
memory_exports_keep_type_writes_and_receiver_outcomes_together :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=report_test_open("tests/fixtures/memory_types",report_test_workspace(t)); defer report_test_close(a)
    path_test_click(t,a,path_test_overview,"Types (")
    filter_test_type(t,a,"Search types or fields","lifecycles.Pair")
    path_test_click(t,a,path_test_overview,"File",true) // Collapsed groups still match the filter.
    report:=build_memory_report(a,.Filtered)
    if !testing.expect_value(t,len(report.rows),1) { return }
    seen:=make(map[string]bool)
    for fact in report.rows[0].facts {
        if len(fact.paths)==0 { continue }
        site:=report.sites[fact.site-1]
        if site.expression!="released.data = fresh()" && site.expression!="retained.data = fresh()" { continue }
        for id in fact.paths {
            p:=report.paths[id-1]; if p.query.kind!=.Outcome { continue }
            released:=site.expression=="released.data = fresh()"
            testing.expect_value(t,p.fate,"Released" if released else "No release traced")
            saw_release:=false; for step in p.steps { saw_release=saw_release || step.kind=="Release" }
            testing.expect_value(t,saw_release,released); seen[site.label]=true
        }
    }
    testing.expect_value(t,len(seen),2)
}

@test
memory_review_distinguishes_identical_statements_in_one_caller :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=report_test_workspace(t); src:=e.join_path(base,"source")
    testing.expect(t,os.make_directory_all(src)==nil)
    code:="package repeated\ninspect :: proc() {\n { p:=new(int); _=p^ }\n { p:=new(int); _=p^ }\n}\n"
    testing.expect(t,os.write_entire_file(e.join_path(src,"main.odin"),code)==nil)
    a:=report_test_open(src,src); defer report_test_close(a)
    b:=report_test_open(src,src); defer report_test_close(b)
    memory_reviews_load(a); memory_reviews_load(b)
    indices:=make([dynamic]int)
    for w,i in a.cleanup_review.overview.warnings {
        if w.kind==.Unreleased && w.site.text=="new(int)" { append(&indices,i) }
    }
    if !testing.expect_value(t,len(indices),2) { return }
    left,right:=indices[0],indices[1]
    testing.expect(t,memory_review_anchor(a,left)==memory_review_anchor(a,right) && memory_review_key(a,left)!=memory_review_key(a,right))
    testing.expect(t,memory_save_disposition(a,left,"First occurrence",true))
    _,inherited:=memory_disposition(a,right); testing.expect(t,!inherited)
    b_right:= -1
    for w,i in b.cleanup_review.overview.warnings {
        if w.site.source==a.cleanup_review.overview.warnings[right].site.source && w.kind==.Unreleased { b_right=i; break }
    }
    if !testing.expect(t,b_right>=0) { return }
    testing.expect(t,memory_save_disposition(b,b_right,"Second occurrence",true))
    reopened:=report_test_open(src,src); defer report_test_close(reopened); memory_reviews_load(reopened)
    testing.expect_value(t,len(reopened.cleanup_review.reviews.records),2)
    // A changed target is a new analysis even when these statements still match.
    other:=report_test_open(src,src); defer report_test_close(other)
    other.project.config={target="linux_arm64",odin_root=ODIN_ROOT}
    other.catalog=new(e.Catalog); other.catalog^=e.build_catalog(src,&other.project.config)
    await_memory_review(other); memory_reviews_load(other)
    testing.expect_value(t,memory_report_target(other),"linux_arm64")
    testing.expect_value(t,len(other.cleanup_review.overview.warnings),len(a.cleanup_review.overview.warnings))
    for _,i in other.cleanup_review.overview.warnings { _,accepted:=memory_disposition(other,i); testing.expect(t,!accepted) }
}
