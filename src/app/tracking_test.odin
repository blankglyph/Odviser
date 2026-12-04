package main

import "core:mem"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import trace "../tracking"
import ui "../ui"
import sample "../../tests/fixtures/memory_runtime"
import "core:testing"

@test
tracking_snapshot_import_controls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Runtime observations",true)
    path_test_click(t,a,path_test_overview,"Tracking snapshot JSON path",true)
}

TRACKING_FIXTURE :: "tests/fixtures/memory_runtime"
tracking_test_write :: proc(t:^testing.T,dir:string,s:trace.Snapshot)->string {
    dir_err:=os.make_directory_all(dir)
    testing.expectf(t,dir_err==nil || dir_err==.Exist && os.is_directory(dir),"Create %s: %v",dir,dir_err)
    file:=e.join_path(dir,"sample.json"); bytes,err:=json.marshal(s)
    testing.expect(t,err==nil && os.write_entire_file(file,bytes)==nil); return file
}
tracking_test_warning :: proc(a:^Editor,procedure:string)->int {
    v:=&a.cleanup_review
    for w,i in v.overview.warnings {
        if w.kind==.Unreleased && a.catalog.entries[v.index.allocations[w.allocation].site.entry].name==procedure { return i }
    }
    return -1
}
@test
tracking_real_snapshot_preserves_findings_and_opens_graph :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    dir:=report_test_workspace(t); a:=report_test_open(TRACKING_FIXTURE,dir); defer report_test_close(a)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    input,run_id:string
    when #config(ODVISER_TRACKING_SAMPLE,"")!="" {
        input=e.absolute_path(#config(ODVISER_TRACKING_SAMPLE,""))
        fixture:trace.Snapshot
        if !testing.expect(t,json.unmarshal_string(report_test_text(t,input),&fixture)==nil) { return }
        run_id=fixture.run
    } else {
        fixture:=sample.observe("runtime-regression",false)
        input=tracking_test_write(t,dir,fixture); run_id=fixture.run
    }
    v:=&a.cleanup_review; state:=&v.tracking
    warnings,_:=json.marshal(v.overview.warnings); allocs,_:=json.marshal(v.overview.allocations)
    counts:=v.section_counts; skipped:=tracking_test_warning(a,"skipped")
    if !testing.expectf(t,skipped>=0,"Expected a static warning on the untaken path") { return }
    if !testing.expectf(t,memory_export(a,.Overview,.JSON),"%s",a.status) { return }
    whole_path:=e.join_path(e.metadata_dir(dir),"memory-overview.json")
    testing.expect(t,!strings.contains(report_test_text(t,whole_path),`"runtime_observations"`))
    testing.expect(t,memory_save_disposition(a,skipped,"Reviewed separately from run coverage",true))
    fingerprint:=memory_review_key(a,skipped)
    path_test_click(t,a,path_test_overview,"Runtime observations",true)
    filter_test_type(t,a,"Tracking snapshot JSON path",input)
    path_test_click(t,a,path_test_overview,"Import snapshot",true)
    o:=state.overlay
    if !testing.expectf(t,o!=nil,"%s",a.status) { return }
    static_report:=build_memory_report(a,.Overview)
    runtime_report,present:=static_report.runtime_observations.?
    if !testing.expect(t,present && len(runtime_report.observations)==4) { return }
    for observed in runtime_report.observations {
        testing.expect(t,observed.site>0 && static_report.sites[observed.site-1].line==observed.observation.line)
    }
    testing.expect(t,strings.contains(memory_report_markdown(&static_report),"Runtime observations"))
    if !testing.expectf(t,memory_export(a,.Overview,.JSON),"%s",a.status) { return }
    exported:=report_test_json(t,whole_path)
    runtime_bytes,decoded:=exported.runtime_observations.?
    if !testing.expect(t,decoded && len(runtime_bytes.observations)==4) { return }
    testing.expect(t,runtime_bytes.run==run_id && runtime_bytes.total_records==4)
    for item in runtime_bytes.observations {
        testing.expect(t,item.observation==o.snapshot.records[item.record_number-1])
        testing.expect_value(t,exported.sites[item.site-1].line,item.observation.line)
    }
    if !testing.expectf(t,o.matched==4 && len(o.groups)==3,"%s",a.status) { return }
    for procedure in ([3]string{"retained","pending","rejected"}) {
        kind:="Bad free" if procedure=="rejected" else "Outstanding allocation"
        path_test_click(t,a,path_test_overview,fmt.tprintf("%s · %s",kind,procedure))
        group:=state.selected
        if !testing.expect(t,group>=0) { return }
        g:=o.groups[group]
        if procedure=="retained" {
            if !testing.expect_value(t,len(g.records),2) { return }
            r1,r2:=o.snapshot.records[g.records[0]],o.snapshot.records[g.records[1]]
            testing.expect(t,r1.pointer!=r2.pointer && r1.size==size_of(int) && r2.size==r1.size)
            testing.expectf(t,strings.contains(g.comparison,"no release"),"%s",g.comparison)
        }
        if procedure=="pending" { testing.expectf(t,strings.contains(g.comparison,"traces a release"),"%s",g.comparison) }
        if procedure=="rejected" { testing.expect(t,strings.contains(g.comparison,"Static analysis flags this release site")) }
        if procedure=="retained" {
            path_test_click(t,a,path_test_details,"Open observed site in Source",true)
            testing.expect(t,a.view_mode==.Source && a.source_view_content.whole_file && a.source_location==g.site.source)
            path_test_click(t,a,path_test_graph,fmt.tprintf("Show run records (%d)",group+1))
            testing.expect(t,cleanup_tab_active(a) && state.selected==group)
        }
        path_test_click(t,a,path_test_details,"Open observed site in graph")
        if !testing.expect(t,a.viewing && a.body_source==a.catalog.entries[g.site.entry].source) { return }
        node:=e.node_by_id(current_graph(a),a.selected)
        if !testing.expect(t,node!=nil && a.selection[node.id]) { return }
        groups:=tracking_node_groups(a,current_graph(a),node.id)
        testing.expect(t,len(groups)==1 && groups[0]==group && node.source.offset<=g.site.source.offset && node.source.end_offset>=g.site.source.end_offset)
        path_test_click(t,a,path_test_graph,fmt.tprintf("Show run records (%d)",group+1))
        testing.expect(t,cleanup_tab_active(a) && state.selected==group)
    }
    path_test_click(t,a,path_test_overview,"Return to static overview")
    memory_list_choose(v,{item=skipped},"")
    ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
    if !testing.expectf(t,memory_export(a,.Selected,.JSON),"%s",a.status) { return }
    untouched:=report_test_json(t,e.join_path(e.metadata_dir(dir),"memory-selected.json"))
    run,has_run:=untouched.runtime_observations.?
    testing.expect(t,len(untouched.paths)==1 && has_run && run.run==run_id && run.total_records==4 && len(run.observations)==0)
    shown:=false
    for c in a.ui.commands { if txt,ok:=c.variant.(ui.Command_Text); ok && strings.contains(txt.str,"has no matched record here") { shown=true } }
    testing.expect(t,shown,"Untaken static finding must retain unknown coverage")
    review,accepted:=memory_disposition(a,skipped)
    testing.expect(t,accepted && review.reason=="Reviewed separately from run coverage" && review.fingerprint==fingerprint)
    after,_:=json.marshal(v.overview.warnings); after_allocs,_:=json.marshal(v.overview.allocations)
    testing.expect(t,v.section_counts==counts && string(warnings)==string(after) && string(allocs)==string(after_allocs))
    reopened:=report_test_open(TRACKING_FIXTURE,dir); defer report_test_close(reopened)
    clear_cleanup_review(&reopened.cleanup_review)
    reopened.catalog.syntax_pending=true; tracking_restore(reopened)
    testing.expect(t,reopened.cleanup_review.tracking.waiting_for_syntax && reopened.cleanup_review.tracking.overlay==nil)
    reopened.catalog.syntax_pending=false
    for &entry in reopened.catalog.entries { if entry.name=="retained" { open_body(reopened,&entry); break } }
    await_memory_review(reopened)
    tracking_restore(reopened)
    restored:=reopened.cleanup_review.tracking.overlay
    if !testing.expect(t,restored!=nil && restored.snapshot.run==run_id && restored.matched==4) { return }
    marked,unmarked:=0,0
    for node in current_graph(reopened).nodes {
        if len(tracking_node_groups(reopened,current_graph(reopened),node.id))>0 { marked+=1 } else { unmarked+=1 }
    }
    testing.expect(t,marked==1 && unmarked>0)
}

@test
tracking_import_keeps_unmatched_and_ambiguous_records :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    dir:=report_test_workspace(t); a:=report_test_open(TRACKING_FIXTURE,dir); defer report_test_close(a)
    snapshot:=sample.observe("locations",false)
    clean:=snapshot.records[0]; for r in snapshot.records { if r.procedure=="retained" { clean=r; break } }
    sites:=[dynamic]e.Source_Location{}
    for alloc in a.cleanup_review.index.allocations {
        if a.catalog.entries[alloc.site.entry].name=="same_line" { append(&sites,alloc.site.source) }
    }
    if !testing.expect_value(t,len(sites),2) { return }
    snapshot.records={}
    for i in 0..<6 {
        r:=clean
        switch i {
        case 0: r.file="elsewhere/workload.odin"
        case 1: r.procedure="same_line"; r.line=sites[0].line; r.column=0
        case 2: r.procedure="same_line"; r.line=sites[1].line; r.column=sites[1].column
        case 3: r.procedure="another_procedure"
        case 4: r.kind="bad_free" // Only an allocation starts here.
        case 5: r.column+=1
        }
        append(&snapshot.records,r)
    }
    path:=tracking_test_write(t,dir,snapshot)
    if !testing.expect(t,tracking_import(a,path)) { return }
    o:=a.cleanup_review.tracking.overlay
    if !testing.expect(t,o.matched==1 && len(o.groups)==6) { return }
    testing.expect(t,o.groups[0].match=="File outside the indexed project" && o.groups[1].match=="Ambiguous source location")
    testing.expect_value(t,o.groups[2].site.source,sites[1])
    testing.expect(t,strings.contains(o.groups[3].match,"procedure differs"))
    for j in ([2]int{4,5}) { testing.expect(t,strings.contains(o.groups[j].match,"No indexed operation")) }
    all:=build_memory_report(a,.Overview)
    for observed in all.runtime_observations.?.observations { testing.expect(t,(observed.site!=0)==(observed.record_number==3)) }
    // An invalid replacement must preserve the active and persisted snapshot.
    dest,_:=tracking_path(a); original:=report_test_text(t,dest)
    snapshot.format="unknown"; _=tracking_test_write(t,dir,snapshot)
    testing.expect(t,!tracking_import(a,path) && a.cleanup_review.tracking.overlay==o && original==report_test_text(t,dest))
    testing.expect(t,os.write_entire_file(path,`{"format":"odviser.tracking/1","run":"empty?","tracker":"t","checkpoint":"end","target":"linux_amd64"}`)==nil)
    testing.expect(t,!tracking_import(a,path) && a.cleanup_review.tracking.overlay==o && original==report_test_text(t,dest))
    snapshot.format=trace.FORMAT; snapshot.target="different-target"
    _=tracking_test_write(t,dir,snapshot); testing.expect(t,tracking_import(a,path))
    o=a.cleanup_review.tracking.overlay
    testing.expect(t,o.matched==0 && o.groups[2].match=="Build target or defines differ")
}

@test
tracking_reimport_checks_compiled_revision_and_empty_snapshots :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=report_test_workspace(t); src:=e.join_path(base,"source")
    testing.expect(t,os.make_directory_all(src)==nil)
    snapshot:=sample.observe("revisions",false)
    file:=e.join_path(src,"workload.odin"); work:=report_test_text(t,e.join_path(TRACKING_FIXTURE,"workload.odin"))
    testing.expect(t,os.write_entire_file(file,work)==nil)
    // A manifest entry absent in this checkout limits comparisons even for unchanged source.
    path:=tracking_test_write(t,base,snapshot)
    {
        a:=report_test_open(src,src); defer report_test_close(a)
        if !testing.expect(t,tracking_import(a,path)) { return }
        o:=a.cleanup_review.tracking.overlay
        testing.expect(t,o.matched==4 && strings.contains(o.groups[0].comparison,"Another file in the run manifest"))
    }
    testing.expect(t,os.write_entire_file(file,e.cat("// source revision two\n",work))==nil)
    {
        a:=report_test_open(src,src); defer report_test_close(a)
        tracking_restore(a); o:=a.cleanup_review.tracking.overlay
        if !testing.expect(t,o!=nil && o.matched==0 && len(o.groups)==3) { return }
        for g in o.groups { testing.expect(t,g.match=="Source changed since this run" && g.site.source.file=="") }
        clear(&snapshot.records); snapshot.run="empty-run"
        _=tracking_test_write(t,base,snapshot); testing.expect(t,tracking_import(a,path))
        o=a.cleanup_review.tracking.overlay
        testing.expect(t,o.snapshot.run=="empty-run" && len(o.groups)==0)
        static_count:=0; for p in a.cleanup_review.overview.allocations { static_count+=len(p.outcomes) }
        testing.expect(t,static_count>0)
        delete_key(&snapshot.sources,"workload.odin")
        append(&snapshot.records,trace.Record{kind="outstanding",file="workload.odin",line=7})
        _=tracking_test_write(t,base,snapshot); testing.expect(t,tracking_import(a,path))
        testing.expect(t,a.cleanup_review.tracking.overlay.groups[0].match=="Build-time source digest unavailable")
        dest,_:=tracking_path(a); testing.expect(t,os.exists(dest) && e.path_is_within(e.metadata_dir(src),dest))
    }
}

@test
tracking_site_cannot_identify_a_caller :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    dir:=report_test_workspace(t); a:=report_test_open("tests/fixtures/memory_call_fates",dir); defer report_test_close(a)
    v:=&a.cleanup_review
    site:e.Cleanup_Site
    for alloc in v.index.allocations { if a.catalog.entries[alloc.site.entry].name=="remember" { site=alloc.site; break } }
    if !testing.expect(t,site.source.file!="") { return }
    snapshot:=trace.Snapshot{format=trace.FORMAT,run="source-only",target=memory_report_target(a),tracker="heap",checkpoint="shutdown"}
    snapshot.sources["calls.odin"]=trace.source_hash(transmute([]u8)a.catalog.entries[site.entry].file.src)
    append(&snapshot.records,{kind="outstanding",file="calls.odin",procedure="remember",line=site.source.line,column=site.source.column,size=6})
    path:=tracking_test_write(t,dir,snapshot)
    if !testing.expect(t,tracking_import(a,path)) { return }
    o:=v.tracking.overlay
    testing.expect(t,o.matched==1 && strings.contains(o.groups[0].comparison,"no caller or branch identity"))
    report_test_select(t,a)
    report:=build_memory_report(a,.Selected)
    runtime:=report.runtime_observations.?
    if !testing.expect(t,len(report.paths)==1 && len(runtime.observations)==1) { return }
    testing.expect(t,report.paths[0].result_binding=="leaked" && strings.contains(runtime.observations[0].static_comparison,"no caller"))
    if !testing.expectf(t,memory_export(a,.Selected,.JSON),"%s",a.status) { return }
    selected:=report_test_json(t,e.join_path(e.metadata_dir(dir),"memory-selected.json"))
    matched,ok:=selected.runtime_observations.?
    if !testing.expect(t,len(selected.paths)==1 && ok && len(matched.observations)==1) { return }
    testing.expect(t,selected.paths[0].result_binding=="leaked" && matched.observations[0].observation==snapshot.records[0])
    for step in report.paths[0].steps { testing.expect(t,step.kind!="Release") }
    path_test_click(t,a,path_test_overview,"Clear",true)
    filter_test_type(t,a,"Search warnings","no_finding_matches_this")
    empty:=build_memory_report(a,.Filtered)
    testing.expect(t,len(empty.rows)==0 && len(empty.runtime_observations.?.observations)==0 && empty.runtime_observations.?.total_records==1)
    if !testing.expectf(t,memory_export(a,.Filtered,.JSON),"%s",a.status) { return }
    filtered:=report_test_json(t,e.join_path(e.metadata_dir(dir),"memory-filtered.json"))
    omitted,has_run:=filtered.runtime_observations.?
    testing.expect(t,has_run && omitted.run==snapshot.run && omitted.total_records==1 && len(omitted.observations)==0)
    // Explicitly mismatched defines with the same target must not attach.
    snapshot.defines=[]string{"TEST_FEATURE=true"}
    _=tracking_test_write(t,dir,snapshot); testing.expect(t,tracking_import(a,path))
    testing.expect(t,v.tracking.overlay.matched==0)
}
