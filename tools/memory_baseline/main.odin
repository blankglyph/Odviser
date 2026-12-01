package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import e "../../src/engine"

Site :: struct { file, procedure: string, line, column: int, text: string, iteration:string `json:",omitempty"` }
Procedure :: struct { file, name: string, first, last: int }
Ordered_Step :: struct { kind:e.Memory_Evidence_Kind, site:Site }
Warning :: struct {
    site: Site,
    kind: e.Memory_Warning_Kind,
    possible: bool,
    prior_iteration:bool `json:",omitempty"`,
    related: Site,
    ordered_path: [dynamic]Ordered_Step `json:",omitempty"`,
}
Ownership :: struct { site:Site, field,flag:string, state:e.Memory_Ownership_State, returns,limited:bool, steps:[dynamic]Ordered_Step `json:",omitempty"` }
Outcome :: struct { site: Site, allocator: string, fate: e.Memory_Fate, stop:string `json:",omitempty"`, steps:[dynamic]Ordered_Step `json:",omitempty"` }
Owner_Store :: struct {site:Site, owner:string, status:e.Memory_Owner_Status}
Borrow_Origin :: struct {site:Site, unknown:bool}
Allocation :: struct { site: Site, fate: e.Memory_Fate, outcomes: [dynamic]Outcome }
Selector :: struct { file, procedure:string, line,column,end_offset:int, write,fallback:bool }
Field_Counts :: struct { reads, writes, fallback_reads, fallback_writes, mixed: int }
Call_Target :: struct { file,procedure:string, line,column:int }
Call_Record :: struct {
    site:Site, operand:string, mode:e.Cleanup_Indirect_Mode, reason:e.Memory_Call_Reason,
    inline_callback:bool `json:"inline_callback,omitempty"`,
    project_targets,external_targets,supplied_callbacks:[dynamic]Call_Target,
}
Async_Lifetime :: struct { handoff,caller:Site, target,member,subject,allocator:string, argument:int, state:e.Memory_Async_State, limited,possible:bool, steps:[dynamic]Ordered_Step }
Indirect :: struct { records, without_targets: int }
Limits :: struct {
    points, reset_discovery, conditions, overview: bool,
    ordered_allocations: [dynamic]Site,
    limited_async_handoffs,limited_borrow_queries:int,
    limited_ownership_queries: [dynamic]Site,
    limited_reset_queries: [dynamic]Site,
}
Wrapper :: struct {
    handle,kind:string, site:Site,
    parents,bookkeeping_allocators:[dynamic]string,
    capabilities:map[string]string,
    allocation_instances,possible_map_growth,possible_bad_free_growth:int,
}
Boundary :: struct { site:Site, api:string, kind:e.Memory_Boundary_Kind, evidence:string, conditional:bool }
Snapshot :: struct {
    boundaries:[dynamic]Boundary,
    allocator_interfaces:[dynamic]Wrapper,
    target: string,
    include_tests: bool,
    points_limit, flow_limit, value_layers, order_work_limit, order_call_depth: int,
    source_hashes: map[string]u64,
    owners, procedures, field_accesses, fallback_accesses: int,
    receiver_fields: map[string]Field_Counts,
    selectors:[dynamic]Selector,
    ownership:[dynamic]Ownership,
    owner_stores:[dynamic]Owner_Store `json:",omitempty"`,
    borrow_origins:[dynamic]Borrow_Origin `json:",omitempty"`,
    ownership_work_limit:int,
    borrow_use_sites,borrow_path_limit,borrow_work_limit:int,
    borrow_states:map[string]int,
    async_context_limit,async_call_depth,async_member_limit:int,
    summarized_loops,widened_loop_contexts,summarized_container_procedures:int,
    scopes: [dynamic]Procedure,
    warnings: [dynamic]Warning,
    warning_kinds: map[string]int,
    indirect: map[string]Indirect,
    indirect_calls:[dynamic]Call_Record,
    async_lifetimes:[dynamic]Async_Lifetime,
    allocations: [dynamic]Allocation,
    resets: [dynamic]Site,
    limits: Limits,
}

site_for :: proc(idx:^e.Cleanup_Index,c: ^e.Catalog, site: e.Cleanup_Site) -> Site {
    path, _ := e.relative_path(c.root, site.source.file)
    return {path, c.entries[site.entry].name, site.source.line, site.source.column, site.text,e.memory_iteration_title(idx,site)}
}

// Additional procedure names request the evidence used by the interactive overview.
// The historical baseline takes just SOURCE and the test-file setting.
selected :: proc(name:string)->bool {
    for wanted in os.args[3:] { if wanted==name || wanted=="*" { return true } }
    return false
}

proof_steps :: proc(idx:^e.Cleanup_Index,c:^e.Catalog,proof:e.Memory_Evidence)->(steps:[dynamic]Ordered_Step) {
    for step in proof.steps { append(&steps,Ordered_Step{step.kind,site_for(idx,c,step.site)}) }
    delete(proof.steps)
    return
}

main :: proc() {
    if len(os.args) < 3 || os.args[2] != "include" && os.args[2] != "exclude" {
        fmt.eprintln("Expected SOURCE include|exclude [PROCEDURE ...]"); os.exit(2)
    }
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    report := Snapshot{include_tests=os.args[2]=="include"}
    report.order_work_limit=e.MEMORY_ORDER_WORK_LIMIT; report.order_call_depth=e.MEMORY_EVIDENCE_CALL_DEPTH
    report.points_limit = e.CLEANUP_POINTS_LIMIT
    report.flow_limit = e.CLEANUP_FLOW_LIMIT
    report.value_layers = e.CLEANUP_VALUE_LAYERS
    report.target = strings.to_lower(fmt.aprintf("%v_%v", ODIN_OS, ODIN_ARCH))
    // Empty cache path. The external project is only a catalog input.
    c := e.build_catalog(e.absolute_path(os.args[1]), &e.Config{odin_root=ODIN_ROOT})
    for diagnostic in c.diagnostics {
        if !diagnostic.warning {
            fmt.eprintln(diagnostic.source.file, diagnostic.message); os.exit(1)
        }
    }
    for file in c.sources {
        if e.path_is_within(c.root, file.path) {
            path, _ := e.relative_path(c.root, file.path)
            report.source_hashes[path] = file.hash
        }
    }
    for entry in c.entries {
        if entry.kind != .Procedure || !entry.active || !entry.project_source || entry.body == nil { continue }
        if entry.test_file && !report.include_tests { continue }
        path, _ := e.relative_path(c.root, entry.source.file)
        append(&report.scopes, Procedure{path, entry.name, entry.source.line, entry.body.end.line})
    }
    if len(report.scopes)==0 { fmt.eprintln("No active project procedure bodies"); os.exit(1) }
    idx := e.build_cleanup_index(&c, report.include_tests,measure_selectors=true)
    overview := e.memory_overview(&idx, &c)
    lookup:e.Memory_Evidence_Index
    if len(os.args)>3 {
        lookup=e.memory_evidence_index(&idx,&overview)
        for b in idx.backing_borrows {
            if b.site.source.line>0 && selected(c.entries[b.site.entry].name) {
                append(&report.borrow_origins,Borrow_Origin{site_for(&idx,&c,b.site),b.unknown})
            }
        }
        for owner in overview.owners { for store in owner.stores {
            site:=idx.stores[store].site
            if selected(c.entries[site.entry].name) {
                append(&report.owner_stores,Owner_Store{site_for(&idx,&c,site),owner.label,owner.status})
            }
        } }
    }
    for event in idx.boundaries {
        proof:=event.reference
        if event.source.file!="" && !strings.has_prefix(proof,"https://") {
            path,_:=e.relative_path(c.root,event.source.file)
            proof=fmt.aprintf("%s:%d",path,event.source.line)
        }
        append(&report.boundaries,Boundary{site_for(&idx,&c,event.site),event.api,event.kind,proof,event.guard!=e.GUARD_TRUE})
    }
    for g,i in overview.allocators {
        if g.interface==nil { continue }
        w:=Wrapper{handle=g.label,kind=fmt.aprintf("%v",g.interface.kind),site=site_for(&idx,&c,g.site),allocation_instances=len(g.allocations)}
        for source in overview.allocators {
            for id in g.interface.parents { if id==source.identity { append(&w.parents,source.label) } }
            for id in g.interface.metadata { if id==source.identity { append(&w.bookkeeping_allocators,source.label) } }
        }
        for op in e.Allocator_Op { w.capabilities[fmt.aprintf("%v",op)]=e.allocator_capability_text(g.caps[op]) }
        for ledger in overview.bookkeeping { if ledger.wrapper==i {
            if ledger.field=="allocation_map" { w.possible_map_growth=len(ledger.growth) }
            else { w.possible_bad_free_growth=len(ledger.growth) }
        } }
        append(&report.allocator_interfaces,w)
    }
    report.async_context_limit=e.MEMORY_ASYNC_CONTEXTS; report.async_call_depth=e.MEMORY_ASYNC_DEPTH; report.async_member_limit=e.MEMORY_ASYNC_MEMBERS
    report.limits.limited_async_handoffs=overview.async_limited
    for item in overview.async_lifetimes {
        row:=Async_Lifetime{handoff=site_for(&idx,&c,item.handoff),member=item.member,subject=item.subject,state=item.state,limited=item.limited,possible=item.possible,argument=item.argument}
        if item.allocator>=0 { row.allocator=overview.allocators[item.allocator].label }
        if item.caller!=0 { row.caller=site_for(&idx,&c,idx.call_sites[item.caller]) }
        if item.target>=0 { row.target=c.entries[item.target].name }
        for step in item.steps { append(&row.steps,Ordered_Step{step.kind,site_for(&idx,&c,step.site)}) }
        append(&report.async_lifetimes,row)
    }
    borrow_sites:map[e.Source_Location]bool
    report.borrow_work_limit=e.BORROW_WORK_LIMIT; report.borrow_path_limit=e.BORROW_PATH_LIMIT
    for b in overview.borrows {
        borrow_sites[b.use.source]=true; report.borrow_states[fmt.aprintf("%v",b.state)]+=1
        if b.limited { report.limits.limited_borrow_queries+=1 }
    }
    report.borrow_use_sites=len(borrow_sites)
    report.summarized_container_procedures=len(idx.summarized_containers)
    report.summarized_loops=overview.summarized_loops
    report.widened_loop_contexts=len(idx.widened_loops)
    report.owners = len(overview.owners)
    report.procedures = len(overview.procedures)
    report.field_accesses = len(idx.fields)
    for site,nodes in idx.selector_nodes {
        path,_:=e.relative_path(c.root,site.source.file)
        fallback:=false
        for node in nodes { if idx.fallback[node] { fallback=true; break } }
        append(&report.selectors,Selector{path,c.entries[site.entry].name,site.source.line,site.source.column,site.source.end_offset,site.write,fallback})
    }
    field_scopes:=make(map[int]string)
    for field in idx.fields {
        scope,seen:=field_scopes[field.entry]
        if !seen {
            decl:=c.entries[field.entry]
            path,_:=e.relative_path(c.root,decl.source.file)
            scope=fmt.aprintf("%s:%d %s",path,decl.source.line,decl.name)
            field_scopes[field.entry]=scope
        }
        counts:=report.receiver_fields[scope]
        if field.write { counts.writes+=1 } else { counts.reads+=1 }
        if idx.mixed_receiver[field.node] { counts.mixed+=1 }
        if idx.fallback[field.node] {
            report.fallback_accesses+=1
            if field.write { counts.fallback_writes+=1 } else { counts.fallback_reads+=1 }
        }
        report.receiver_fields[scope]=counts
    }
    for mode in e.Cleanup_Indirect_Mode { report.indirect[fmt.aprintf("%v",mode)] = {} }
    for record in idx.indirect {
        total := &report.indirect[fmt.aprintf("%v",record.mode)]
        total.records += 1
        if len(idx.call_targets[record.call])==0 { total.without_targets += 1 }
        site:=idx.call_sites[record.call]
        row:=Call_Record{site=site_for(&idx,&c,site),operand=site.label,mode=record.mode,reason=record.reason,inline_callback=record.inline_callback}
        targets:=idx.call_targets[record.call]
        for members,j in ([3][]int{targets[:],record.external_targets[:],record.supplied_targets[:]}) {
            for t in members {
                decl:=c.entries[t]
                root:=c.root if decl.project_source else ODIN_ROOT
                path,_:=e.relative_path(root,decl.source.file)
                out:=&row.project_targets if j==0 else &row.external_targets if j==1 else &row.supplied_callbacks
                append(out,Call_Target{path,decl.name,decl.source.line,decl.source.column})
            }
        }
        append(&report.indirect_calls,row)
    }
    for kind in e.Memory_Warning_Kind { report.warning_kinds[fmt.aprintf("%v",kind)] = 0 }
    for warning in overview.warnings {
        row := Warning{site=site_for(&idx,&c, warning.site), kind=warning.kind, possible=warning.possible,prior_iteration=warning.prior_iteration}
        if warning.has_related {
            row.related = site_for(&idx,&c, warning.related)
        }
        steps:=warning.ordered_steps
        if warning.kind==.Async_Lifetime { steps=overview.async_lifetimes[warning.async_row].steps }
        for step in steps { append(&row.ordered_path,Ordered_Step{step.kind,site_for(&idx,&c,step.site)}) }
        report.warning_kinds[fmt.aprintf("%v",warning.kind)] += 1
        append(&report.warnings,row)
    }
    for allocation, i in idx.allocations {
        value := overview.allocations[i]
        row := Allocation{site=site_for(&idx,&c, allocation.site), fate=value.fate}
        for outcome,j in value.outcomes {
            label := overview.allocators[outcome.allocator].label if outcome.allocator>=0 else ""
            site := e.memory_outcome_site(&idx, i, outcome)
            out:=Outcome{site=site_for(&idx,&c,site),allocator=label,fate=outcome.fate}
            if selected(row.site.procedure) {
                proof:=e.memory_evidence(&lookup,{.Outcome,i,j})
                out.steps=proof_steps(&idx,&c,proof); out.stop=fmt.aprintf("%v",proof.stop)
            }
            append(&row.outcomes,out)
        }
        append(&report.allocations,row)
    }
    for a,i in overview.allocations { if a.order_limited { append(&report.limits.ordered_allocations,site_for(&idx,&c,idx.allocations[i].site)) } }
    report.ownership_work_limit=e.OWNERSHIP_WORK_LIMIT
    for row,i in idx.ownership {
        site:=site_for(&idx,&c,row.site)
        out:=Ownership{site=site,field=row.field,flag=row.flag,state=row.state,returns=row.release<0,limited=row.limited}
        if selected(site.procedure) { out.steps=proof_steps(&idx,&c,e.memory_evidence(&lookup,{.Ownership,i,0})) }
        append(&report.ownership,out)
        if row.limited { append(&report.limits.limited_ownership_queries,site) }
    }
    report.limits.overview = overview.limited
    report.limits.points = idx.points_limited
    report.limits.reset_discovery = idx.reset_flow_limited
    for reset, i in idx.resets {
        site := site_for(&idx,&c, reset.site)
        append(&report.resets, site)
        findings := e.cleanup_findings(&idx, i)
        if findings.limited { append(&report.limits.limited_reset_queries, site) }
    }
    report.limits.conditions = idx.conditions.limited
    data, err := json.marshal(report, {use_enum_names=true})
    if err != nil { fmt.eprintln(err); os.exit(1) }
    fmt.println(string(data))
}
