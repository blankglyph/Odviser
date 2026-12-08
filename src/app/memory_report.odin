package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import e "../engine"
import ui "../ui"

Memory_Report_Scope :: enum { Filtered, Overview, Selected }
Memory_Report_Format :: enum { Markdown, JSON }
Memory_Report_Site :: struct {
    file,procedure,expression,label,condition,iteration:string,
    line,column,offset,end_offset:int, deferred:bool,
}
Memory_Report_Step :: struct { kind:string, site,caller:int }
Memory_Report_Path :: struct {
    query:e.Memory_Evidence_Selection,
    allocation_id,allocation_site,caller_id,caller_site,allocator_id,allocator_site:int,
    allocator,fate,stop,uncertainty,ownership,result_binding,assessment:string,
    path_scope:string,
    last_supported_site:int `json:",omitempty"`,
    allocator_lifetime:string `json:",omitempty"`,
    reset_site:int `json:",omitempty"`,
    possible,outcome_limited,ordering_limited:bool, work:int, caller_chain:[dynamic]int, steps:[dynamic]Memory_Report_Step,
}
Memory_Report_Fact :: struct { label:string, site:int, paths:[]int }
Memory_Report_Lifetime_Count :: struct { group,evidence:string, outcomes:int }
Memory_Report_Row :: struct {
    section:Overview_Section, item:int, title,detail,level,kind:string,
    fingerprint,disposition,reason:string,
    facts:[dynamic]Memory_Report_Fact, paths:[dynamic]int,
}
Memory_Report_Limits :: struct {
    overview,conditions,points,reset_discovery,allocator,scope,interrupted:bool,
    returned_values,handoffs,type_resolution:bool,
    ordered_allocations,ownership_observations,async_handoffs,borrow_queries,summarized_loops,summarized_containers:int,
    evidence_work_budget,evidence_call_depth,order_work_budget,ownership_work_budget,borrow_work_budget,points_budget,flow_budget:int,
    async_context_limit,async_call_depth,async_member_limit,borrow_path_limit,value_layers:int,
}
Memory_Report :: struct {
    analysis_scope:string,
    version:int, source_root,target:string, configuration:e.Config, include_tests:bool,
    scope:Memory_Report_Scope, section:Overview_Section, search:string, group:Memory_Group, level:Memory_Level, intentional_only:bool,
    selected_step:int, limits:Memory_Report_Limits, review_error:string,
    rows:[dynamic]Memory_Report_Row, paths:[dynamic]Memory_Report_Path, sites:[dynamic]Memory_Report_Site,
    allocator_lifetimes:[dynamic]Memory_Report_Lifetime_Count `json:",omitempty"`,
    previous_reviews:[dynamic]Memory_Disposition,
    runtime_observations:Maybe(Tracking_Report) `json:",omitempty"`,
}
Memory_Report_Builder :: struct {
    a:^Editor, using report:Memory_Report,
    site_ids:map[e.Cleanup_Site]int, path_ids:map[e.Memory_Evidence_Selection]int,
    lifetime_counts:[e.Memory_Fate][e.Memory_Lifetime_State]int,
}
// References into sites and paths are one-based. Zero means no source witness.
report_site :: proc(b:^Memory_Report_Builder,s:e.Cleanup_Site)->int {
    if s.source.file=="" { return 0 }
    if id,ok:=b.site_ids[s]; ok { return id }
    a:=b.a; idx:=&a.cleanup_review.index; d:=&a.catalog.entries[s.entry]
    file,relative:=e.relative_path(a.catalog.root,s.source.file)
    if !relative { file=s.source.file }
    item:=Memory_Report_Site{file,fmt.aprintf("%s.%s",d.package_name,d.name),s.text,s.label,
                             strings.clone(e.memory_field_guard(idx,a.catalog,s)),e.memory_iteration_title(idx,s),
                             s.source.line,s.source.column,s.source.offset,s.source.end_offset,s.deferred}
    append(&b.sites,item); id:=len(b.sites); b.site_ids[s]=id; return id
}
report_declaration :: proc(a:^Editor,entry:int)->e.Cleanup_Site {
    d:=&a.catalog.entries[entry]
    return {entry=entry,source=d.source,label=d.name,text=d.signature,guard=e.GUARD_TRUE}
}
report_outcome :: proc(v:^Cleanup_Review_View,q:e.Memory_Evidence_Selection)->(e.Memory_Outcome,bool) {
    if e.memory_outcome_selection(q) { return v.overview.allocations[q.index].outcomes[q.outcome],true }
    if q.kind==.Warning {
        w:=v.overview.warnings[q.index]
        if w.kind==.Unreleased { return v.overview.allocations[w.allocation].outcomes[w.outcome],true }
    }
    return {},false
}
report_path :: proc(b:^Memory_Report_Builder,q:e.Memory_Evidence_Selection)->int {
    if id,ok:=b.path_ids[q]; ok { return id }
    v:=&b.a.cleanup_review; idx:=&v.index
    p,cached:=v.paths[q]
    if !cached { p=e.memory_evidence(&v.lookup,q) }
    defer if !cached { delete(p.steps) }
    result:=Memory_Report_Path{query=q,allocation_id=p.allocation,caller_id=p.call,allocator_id=p.allocator,
        assessment=memory_assessment(v,p),allocator="unresolved",fate=memory_fate_title(p.fate),possible=p.possible,work=p.work,
        stop=fmt.aprintf("%v",p.stop),uncertainty=memory_trace_reason(p),path_scope=strings.clone(memory_branch_note(p))}
    if result.uncertainty!="" && len(p.steps)>0 { result.last_supported_site=report_site(b,p.steps[len(p.steps)-1].site) }
    if p.lifetime.state!=.None && q.kind==.Outcome {
        result.allocator_lifetime=e.memory_lifetime_label(p.lifetime.state)
        if p.lifetime.reset>0 { result.reset_site=report_site(b,idx.resets[p.lifetime.reset-1].site) }
        b.lifetime_counts[p.fate][p.lifetime.state]+=1
    }
    if p.allocation>=0 {
        result.allocation_site=report_site(b,idx.allocations[p.allocation].site)
        result.ordering_limited=v.overview.allocations[p.allocation].order_limited
    }
    if p.call!=0 { result.caller_site=report_site(b,idx.call_sites[p.call]) }
    if p.allocator>=0 {
        g:=v.overview.allocators[p.allocator]; result.allocator=e.memory_allocator_display(g)
        if g.has_site { result.allocator_site=report_site(b,g.site) }
    }
    if x,ok:=report_outcome(v,q); ok {
        result.result_binding=x.result; result.outcome_limited=x.limited
        for frame:=x.path;frame!=nil;frame=frame.outer { append(&result.caller_chain,report_site(b,idx.call_sites[frame.call])) }
    }
    if p.ownership>0 {
        own:=idx.ownership[p.ownership-1]; result.ownership=fmt.aprintf("%v · %s (%s)",own.state,own.field,own.flag)
    }
    for step in p.steps {
        caller:=0
        if step.call!=0 { caller=report_site(b,idx.call_sites[step.call]) }
        append(&result.steps,Memory_Report_Step{memory_step_name(step.kind),report_site(b,step.site),caller})
    }
    append(&b.paths,result); id:=len(b.paths); b.path_ids[q]=id; return id
}
report_fact :: proc(b:^Memory_Report_Builder,row:^Memory_Report_Row,label:string,site:e.Cleanup_Site) {
    append(&row.facts,Memory_Report_Fact{label=label,site=report_site(b,site)})
}
report_add_path :: proc(b:^Memory_Report_Builder,row:^Memory_Report_Row,q:e.Memory_Evidence_Selection) {
    append(&row.paths,report_path(b,q))
}
report_outcomes :: proc(b:^Memory_Report_Builder,row:^Memory_Report_Row,indices:[]int,allocator:= -1) {
    for ai in indices {
        for outcome,i in b.a.cleanup_review.overview.allocations[ai].outcomes {
            if allocator<0 || allocator==outcome.allocator { report_add_path(b,row,{.Outcome,ai,i}) }
        }
    }
}
report_releases :: proc(b:^Memory_Report_Builder,row:^Memory_Report_Row,indices:[]int) {
    v:=&b.a.cleanup_review
    for ri in indices {
        rel:=v.index.releases[ri]; s:=rel.site; s.guard=rel.guard
        report_fact(b,row,fmt.aprintf("Release · %v",v.overview.release_effects[ri]),s)
    }
}
report_finding :: proc(b:^Memory_Report_Builder,row:^Memory_Report_Row,i:int) {
    a:=b.a; v:=&a.cleanup_review; w:=v.overview.warnings[i]
    row.fingerprint=memory_review_key(a,i); row.disposition="Open"
    if record,ok:=memory_disposition(a,i); ok { row.disposition="Intentional"; row.reason=strings.clone(record.reason) }
    report_fact(b,row,"Finding",w.site)
    if w.has_related { report_fact(b,row,"Related site",w.related) }
    if w.kind==.Boundary_Cleanup {
        event:=v.index.boundaries[w.boundary]; report_fact(b,row,fmt.aprintf("%s · %s",event.explanation,event.reference),event.site)
    }
    if w.kind==.Use_After_Free || w.kind==.Double_Free {
        guard:=w.site; guard.guard=w.condition
        if w.condition!=e.GUARD_TRUE { report_fact(b,row,"Condition for this hazard",guard) }
    }
}
report_type :: proc(b:^Memory_Report_Builder,row:^Memory_Report_Row,i:int) {
    a:=b.a; v:=&a.cleanup_review; idx:=&v.index; record:=idx.type_memory.records[i]
    report_fact(b,row,"Declaration",report_declaration(a,record.entry))
    for fi in record.fields {
        f:=&idx.type_memory.fields[fi]
        report_fact(b,row,fmt.aprintf("%s · %s · %s",f.name,f.typ,memory_field_summary(idx,f)),f.site)
        for wi in f.writes {
            w:=idx.type_memory.writes[wi]
            report_fact(b,row,fmt.aprintf("%s · %s",f.name,memory_field_write_title(w)),w.site)
            fact:=&row.facts[len(row.facts)-1]; paths:=[dynamic]int{}
            append(&paths,report_path(b,{.Field_Write,wi,0}))
            alternatives,cached:=v.field_alternatives[wi]
            if !cached { alternatives=e.memory_field_alternatives(&v.lookup,wi) }
            for x in alternatives.rows { append(&paths,report_path(b,x.selection)) }
            fact.paths=paths[:]; append(&row.paths,..paths[:])
            if alternatives.limited { report_fact(b,row,"Additional paths may exist beyond the search limit",w.site) }
            if w.partial_contents { report_fact(b,row,"Additional container members could not be identified",w.site) }
        }
        for nested in f.nested_writes {
            report_fact(b,row,nested.path,idx.type_memory.writes[nested.write].site)
            report_add_path(b,row,{.Field_Write,nested.write,0})
        }
        for ri in f.releases { report_add_path(b,row,{.Field_Release,ri,0}) }
        claims:=idx.ownership_by_slot[f.slot]
        for oi in claims { report_add_path(b,row,{.Ownership,oi,0}) }
    }
}
report_row :: proc(b:^Memory_Report_Builder,section:Overview_Section,r:Memory_List_Row) {
    a:=b.a; v:=&a.cleanup_review; idx:=&v.index; o:=&v.overview; i:=r.item
    row:=Memory_Report_Row{section=section,item=i,title=r.title,detail=r.detail,kind=r.kind}
    if r.level!=.All { row.level=memory_level_label(r.level) }
    if section==.Warnings || section==.Notes { report_finding(b,&row,i) }
    if b.scope==.Selected {
        if v.has_site { report_fact(b,&row,"Selected site",v.site) }
        report_add_path(b,&row,v.path_choice.selection)
        append(&b.rows,row); return
    }
    switch section {
    case .Warnings,.Notes:
        report_add_path(b,&row,{.Warning,i,0})
        // A merged row covers every distinct path to its statement.
        for p in r.paths { if p.item!=i { report_add_path(b,&row,{.Warning,p.item,0}) } }
        w:=o.warnings[i]
        if w.kind==.No_Release { for si in o.owners[w.owner].unreleased_stores { report_add_path(b,&row,{.Store,si,-1}) } }
    case .Borrows:
        borrow:=o.borrows[i]; row.title=e.memory_borrow_label(borrow.state); row.detail=e.memory_borrow_detail(borrow)
        report_fact(b,&row,"Use",borrow.use); report_fact(b,&row,"Backing",borrow.owner); report_add_path(b,&row,{.Borrow,i,0})
    case .Types: report_type(b,&row,i)
    case .Owners:
        owner:=o.owners[i]
        for si in owner.stores { report_add_path(b,&row,{.Store,si,-1}) }
        report_releases(b,&row,owner.releases[:]); report_releases(b,&row,owner.possible_releases[:])
        claims:=idx.ownership_by_slot[owner.slot]; for oi in claims { report_add_path(b,&row,{.Ownership,oi,0}) }
    case .Allocators:
        g:=o.allocators[i]
        if g.has_site { report_fact(b,&row,"Allocator",g.site) }
        for op in e.Allocator_Op { report_fact(b,&row,fmt.aprintf("%v · %s",op,e.allocator_capability_text(g.caps[op])),g.site) }
        if g.interface!=nil {
            for group,j in ([2][]int{g.interface.parents[:],g.interface.metadata[:]}) {
                for other in o.allocators {
                    if slice.contains(group,other.identity) {
                        role:="Payload backing" if j==0 else "Bookkeeping allocator"
                        report_fact(b,&row,fmt.aprintf("%s · %s",role,e.memory_allocator_display(other)),other.site)
                    }
                }
            }
            if g.interface.implementation>=0 { report_fact(b,&row,"Allocator procedure",report_declaration(a,g.interface.implementation)) }
        }
        for ri in g.resets { report_fact(b,&row,"Reset",idx.resets[ri].site) }
        for si in g.stores { report_add_path(b,&row,{.Store,si,i}) }
        report_releases(b,&row,g.releases[:]); report_outcomes(b,&row,g.allocations[:],i)
    case .Procedures:
        p:=o.procedures[i]; report_fact(b,&row,"Declaration",report_declaration(a,p.entry))
        report_outcomes(b,&row,p.allocations[:])
        for x in p.call_results { report_add_path(b,&row,{.Outcome,x.allocation,x.outcome_index}) }
        for ai in p.async_rows { report_add_path(b,&row,{.Async,ai,0}) }
        claims:=idx.ownership_by_entry[p.entry]; for oi in claims { report_add_path(b,&row,{.Ownership,oi,0}) }
        report_releases(b,&row,p.releases[:]); report_releases(b,&row,p.possible_releases[:])
        for bi in p.boundaries {
            event:=idx.boundaries[bi]; report_fact(b,&row,fmt.aprintf("%s · %s · %s",event.api,event.explanation,event.reference),event.site)
        }
        for ii in p.indirect {
            call:=idx.indirect[ii]; site:=idx.call_sites[call.call]
            report_fact(b,&row,e.memory_call_reason(call.reason),site)
            targets:=idx.call_targets[call.call]
            for group,j in ([3][]int{targets[:],call.external_targets[:],call.supplied_targets[:]}) {
                for target in group { report_fact(b,&row,"Callback" if j==2 else "External target" if j==1 else "Target",report_declaration(a,target)) }
            }
        }
    }
    append(&b.rows,row)
}
build_memory_report :: proc(a:^Editor,scope:Memory_Report_Scope)->Memory_Report {
    v:=&a.cleanup_review; idx:=&v.index; o:=&v.overview
    if v.lookup.index==nil {
        context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
        v.lookup=e.memory_evidence_index(idx,o)
    }
    memory_reviews_load(a)
    tracking_restore(a)
    f:=v.lists[v.overview_section].filter
    b:=Memory_Report_Builder{a=a}
    b.analysis_scope=strings.clone(memory_scope_label(a,v.scope.projection.reach.scope))
    b.version=1; b.source_root=a.root; b.target=strings.clone(memory_report_target(a)); b.configuration=a.project.config
    b.configuration.exclusions=e.disk_analysis_exclusions(a.root,a.catalog.analysis_settings.exclusions)
    b.configuration.defines={}; append(&b.configuration.defines,..a.catalog.build_defines); b.configuration.target=a.catalog.build_target
    b.include_tests=a.include_tests; b.scope=scope; b.section=v.overview_section; b.selected_step= -1
    if scope!=.Overview { b.search=strings.clone(string(f.bytes[:f.length])); b.group=f.group; b.level=f.level; b.intentional_only=f.intentional_only }
    if scope==.Selected { b.selected_step=v.path_step }
    b.limits={overview=memory_partial_outcome(v,-1),scope=v.scope.projection.incomplete,interrupted=o.interrupted,allocator=idx.allocator_limited,
        returned_values=idx.return_limited,handoffs=idx.handoff_limited,type_resolution=idx.type_limited,
        conditions=idx.conditions.limited,points=idx.points_limited,reset_discovery=idx.reset_flow_limited,
        ordered_allocations=o.order_limited,async_handoffs=o.async_limited,summarized_loops=o.summarized_loops,summarized_containers=memory_container_count(v),
        evidence_work_budget=e.MEMORY_EVIDENCE_WORK_LIMIT,evidence_call_depth=e.MEMORY_EVIDENCE_CALL_DEPTH,order_work_budget=e.MEMORY_ORDER_WORK_LIMIT,
        ownership_work_budget=e.OWNERSHIP_WORK_LIMIT,borrow_work_budget=e.BORROW_WORK_LIMIT,points_budget=e.CLEANUP_POINTS_LIMIT,flow_budget=e.CLEANUP_FLOW_LIMIT,
        async_context_limit=e.MEMORY_ASYNC_CONTEXTS,async_call_depth=e.MEMORY_ASYNC_DEPTH,async_member_limit=e.MEMORY_ASYNC_MEMBERS,
        borrow_path_limit=e.BORROW_PATH_LIMIT,value_layers=e.CLEANUP_VALUE_LAYERS}
    b.limits.ownership_observations=o.ownership_limited
    b.limits.borrow_queries=o.borrow_limited
    b.review_error=v.reviews.load_error
    for section in Overview_Section {
        if scope!=.Overview && section!=v.overview_section { continue }
        memory_list_prepare(a,section); list:=&v.lists[section]
        if scope==.Filtered {
            memory_list_project(list); seen:=make(map[int]bool)
            for hit in list.hits {
                if !seen[hit.row] { seen[hit.row]=true; report_row(&b,section,list.rows[hit.row]) }
            }
        } else {
            for r in list.rows { if scope==.Overview || r.item==v.item { report_row(&b,section,r) } }
        }
    }
    // A fate card spans several allocators and has no selected list item.
    // Its selected outcome still has an exact allocator, caller and witness.
    if scope==.Selected && len(b.rows)==0 && v.path_choice.valid && e.memory_outcome_selection(v.path_choice.selection) {
        q:=v.path_choice.selection
        x:=o.allocations[q.index].outcomes[q.outcome]
        path:=memory_selected_path(v,v.path_choice)
        report_row(&b,.Allocators,{item=x.allocator,title=memory_allocator_name(o,x.allocator),detail=memory_fate_title(path.fate)})
    }
    if scope==.Overview {
        ids:=make([dynamic]string)
        for id,record in v.reviews.records { if !memory_review_current(&v.reviews,record) { append(&ids,id) } }
        slice.sort(ids[:]); for id in ids { append(&b.previous_reviews,copy_review_text(v.reviews.records[id])) }
    }
    tracking_report(&b)
    for fate in ([2]e.Memory_Fate{.Temp,.Arena}) {
        for state in e.Memory_Lifetime_State {
            if n:=b.lifetime_counts[fate][state]; n>0 {
                append(&b.allocator_lifetimes,Memory_Report_Lifetime_Count{memory_fate_title(fate),e.memory_lifetime_label(state),n})
            }
        }
    }
    return b.report
}
memory_export :: proc(a:^Editor,scope:Memory_Report_Scope,format:Memory_Report_Format)->bool {
    if scope==.Selected && !a.cleanup_review.path_choice.valid { a.status="Select a source evidence path first."; return false }
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    path,err:=memory_output_path(a,fmt.aprintf("memory-%s.%s",strings.to_lower(fmt.tprintf("%v",scope)),"md" if format==.Markdown else "json"))
    if err!="" { set_status(a,"%s",err); return false }
    report:=build_memory_report(a,scope); data:[]u8
    switch format {
    case .JSON:
        encoded,failure:=json.marshal(report,{pretty=true,use_enum_names=true})
        if failure!=nil { a.status="Could not encode the memory report."; return false }
        data=encoded
    case .Markdown: data=transmute([]u8)memory_report_markdown(&report)
    }
    if failure:=write_diagnostic(a,path,data,report=true); failure!="" { set_status(a,"%s",failure); return false }
    set_status(a,"Exported %d rows and %d evidence paths to %s",len(report.rows),len(report.paths),path)
    return true
}
memory_report_controls :: proc(a:^Editor)->bool {
    ctx:=&a.ui; v:=&a.cleanup_review; r:=&v.reviews
    if !r.panel { return false }
    memory_reviews_load(a)
    if r.load_error!="" { row(ctx); ui.text(ctx,r.load_error) }
    review_draft_controls(a)
    columns(ctx,3,25)
    for scope in Memory_Report_Scope {
        label:="Filtered section" if scope==.Filtered else "Whole overview" if scope==.Overview else "Selected evidence"
        if ui.tab_button(ctx,label,r.scope==scope) { r.scope=scope }
    }
    columns(ctx,2,25)
    for format in Memory_Report_Format {
        if button(ctx,fmt.tprintf("Export %v",format)) { _=memory_export(a,r.scope,format) }
    }
    row(ctx); if button(ctx,fmt.tprintf("Saved intentional findings (%d)",len(r.records))) { r.history=!r.history }
    if r.history {
        row(ctx,-1); ui.begin_panel(ctx,"Saved memory reviews"); defer ui.end_panel(ctx)
        memory_review_history(a)
    }
    return true
}
