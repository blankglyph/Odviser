package engine

import "base:runtime"
import "core:mem"
import "core:slice"

Memory_Scope_Kind :: enum { Project, Entry, Package, Subtree }
Memory_Scope :: struct { kind:Memory_Scope_Kind, entry,call:int, package_path:string }
Memory_Scope_Graph :: struct {
    procedures:[dynamic]int,
    calls:map[int][dynamic]int,
    indirect:map[int]int,
}
memory_scope_graph :: proc(idx:^Cleanup_Index)->(g:Memory_Scope_Graph) {
    for _,entry in idx.ambients { append(&g.procedures,entry) }
    slice.sort(g.procedures[:])
    for row,i in idx.indirect { g.indirect[row.call]=i }
    for call,site in idx.call_sites {
        if call not_in idx.call_targets && call not_in g.indirect { continue }
        ids:=g.calls[site.entry]; append(&ids,call); g.calls[site.entry]=ids
    }
    for _,&ids in g.calls { slice.sort(ids[:]) }
    return
}

// Procedures with a caller other than themselves.
memory_scope_called :: proc(idx:^Cleanup_Index,g:^Memory_Scope_Graph)->(called:map[int]bool) {
    for entry,calls in g.calls {
        for call in calls {
            targets:=idx.call_targets[call]
            for target in targets {
                if guard,ok:=idx.target_selection[{call,target}]; ok && guard==GUARD_FALSE { continue }
                if target!=entry { called[target]=true }
            }
        }
    }
    return
}

Memory_Reach :: struct {
    scope:Memory_Scope,
    entries,calls:map[int]bool,
    uncertain:[dynamic]int, // indices in Cleanup_Index.indirect
}
memory_reach :: proc(idx:^Cleanup_Index,c:^Catalog,g:^Memory_Scope_Graph,scope:Memory_Scope)->(r:Memory_Reach) {
    r.scope=scope
    queue:=make([dynamic]int,context.temp_allocator)
    if scope.kind==.Entry { append(&queue,scope.entry) }
    else if scope.kind==.Subtree {
        r.calls[scope.call]=true
        targets:=idx.call_targets[scope.call]
        for target in targets {
            if guard,ok:=idx.target_selection[{scope.call,target}]; ok && guard==GUARD_FALSE { continue }
            append(&queue,target)
        }
    } else {
        for entry in g.procedures {
            if scope.kind==.Project || c.entries[entry].package_path==scope.package_path { append(&queue,entry) }
        }
    }
    for head:=0;head<len(queue);head+=1 {
        entry:=queue[head]
        if r.entries[entry] { continue }
        r.entries[entry]=true
        calls:=g.calls[entry]
        for call in calls {
            r.calls[call]=true
            if scope.kind==.Package || scope.kind==.Project { continue }
            targets:=idx.call_targets[call]
            for target in targets {
                if guard,ok:=idx.target_selection[{call,target}]; ok && guard==GUARD_FALSE { continue }
                if !r.entries[target] { append(&queue,target) }
            }
        }
    }
    for row,i in idx.indirect {
        if !r.calls[row.call] { continue }
        if row.reason!=.Resolved || row.possible_external || len(idx.call_targets[row.call])==0 && len(row.external_targets)==0 {
            append(&r.uncertain,i)
        }
    }
    return
}

memory_scope_site :: proc(r:^Memory_Reach,idx:^Cleanup_Index,site:Cleanup_Site)->bool {
    if r.scope.kind==.Project || r.entries[site.entry] { return true }
    if r.scope.kind!=.Subtree { return false }
    root:=idx.call_sites[r.scope.call]
    return site.entry==root.entry && site.order==root.order && site.source==root.source
}

// The path runs from the allocation out toward its callers. Stop at the
// chosen root. An outer caller can explain a release beyond that boundary.
memory_scope_outcome :: proc(r:^Memory_Reach,idx:^Cleanup_Index,entry:int,x:Memory_Outcome)->bool {
    if r.scope.kind==.Package {
        if r.entries[entry] || r.calls[x.call] { return true }
        for p:=x.path;p!=nil;p=p.outer { if r.calls[p.call] { return true } }
        return false
    }
    if !r.entries[entry] { return false }
    current:=entry
    for p:=x.path;p!=nil;p=p.outer {
        if r.scope.kind==.Entry && current==r.scope.entry || r.scope.kind==.Subtree && p.call==r.scope.call { return true }
        if !r.calls[p.call] { return false }
        current=idx.call_sites[p.call].entry
    }
    return x.path!=nil || x.call==0 || r.calls[x.call] || r.scope.kind==.Entry && current==r.scope.entry
}

Memory_Scope_Site :: struct { entry,order:int, source:Source_Location }
memory_scope_key :: proc(site:Cleanup_Site)->Memory_Scope_Site { return {site.entry,site.order,site.source} }
Memory_Projection :: struct {
    reach:Memory_Reach,
    overview:Memory_Overview,
    types:Memory_Type_Index,
    context_sites:map[Memory_Scope_Site]bool,
    visible_allocators,visible_borrows:map[int]bool,
    summarized_containers:int,
    incomplete:bool,
}
memory_scope_related :: proc(p:^Memory_Projection,idx:^Cleanup_Index,site:Cleanup_Site)->bool {
    return memory_scope_site(&p.reach,idx,site) || p.context_sites[memory_scope_key(site)]
}

MEMORY_SCOPE_DIRECT_LIMIT :: 50_000 // states to try before preparing a pruned search
// Restrict the expensive witness search to outside values which can flow to
// an in-scope operation. A shared allocator alone is never a value-flow edge.
// The result answers only for allocations outside the scope.
memory_scope_inputs :: proc(r:^Memory_Reach,idx:^Cleanup_Index,limited:^bool,direct_limit:=MEMORY_SCOPE_DIRECT_LIMIT)->Cleanup_Reached {
    roots,seeds:[dynamic]int
    for a in idx.allocations { if a.value!=0 && !r.entries[a.site.entry] { append(&roots,a.value) } }
    if len(roots)==0 { return {} }
    for read in idx.reads { if memory_scope_site(r,idx,read.site) { memory_value_seeds(&seeds,read.value,false) } }
    for release in idx.releases { if memory_scope_site(r,idx,release.site) { memory_value_seeds(&seeds,release.value,false) } }
    for store in idx.stores { if memory_scope_site(r,idx,store.site) { memory_value_seeds(&seeds,store.value,false) } }
    for boundary in idx.boundaries { if memory_scope_site(r,idx,boundary.site) { memory_value_seeds(&seeds,boundary.value,false) } }
    direct:=Cleanup_Search{index=idx}
    reached:=cleanup_flow(&direct,idx.backward,seeds[:],{backward=true},direct_limit)
    if cleanup_stopping(idx) { limited^=true; return reached }
    if !direct.limited { return reached }
    // A wide search first finds the states those allocations can reach, and
    // skips every other one. That pass reads the whole graph.
    wanted:=make([]bool,idx.next+1)
    for root in roots { wanted[root]=true }
    search:=Cleanup_Search{index=idx,first_state=make([]int,idx.next+1)}
    reached=cleanup_flow(&search,idx.backward,seeds[:],{backward=true,roles=memory_allocation_roles(idx,roots[:]),observations=wanted})
    limited^=limited^ || search.limited
    return reached
}

// Pass the same traces for every scope of one index. Setting idx.stop ends
// the work early with an unusable projection and keeps the finished traces.
memory_project_scope :: proc(idx:^Cleanup_Index,full:^Memory_Overview,lookup:^Memory_Evidence_Index,traces:^Memory_Scope_Traces,reach:Memory_Reach,
                             progress:^Memory_Scope_Progress=nil)->(p:Memory_Projection) {
    p.reach=reach; p.overview=full^; p.types=idx.type_memory
    defer { if cleanup_stopping(idx) { p.incomplete=true } }
    if reach.scope.kind==.Project { return }
    o:=&p.overview; r:=&p.reach
    o.allocations=make([dynamic]Memory_Allocation,len(full.allocations))
    o.order_limited=0
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    temp:=mem.dynamic_arena_allocator(&scratch)
    selected:=make(map[[2]int]int,temp)
    Candidate :: struct { allocation,outcome,trace:int, inside:bool }
    candidates:=make([dynamic]Candidate,temp)
    {
        context.allocator=temp
        inputs:=memory_scope_inputs(r,idx,&p.incomplete)
        if cleanup_stopping(idx) { return }
        missing:[dynamic]Memory_Scope_Job
        trace:=0
        for source,ai in full.allocations {
            a:=idx.allocations[ai]
            outside:=!r.entries[a.site.entry] && cleanup_reached_at(inputs,a.value,1)
            for x,oi in source.outcomes {
                inside:=memory_scope_outcome(r,idx,a.site.entry,x)
                if inside || outside {
                    append(&candidates,Candidate{ai,oi,trace,inside})
                    if trace>=len(traces.rows) || !traces.rows[trace].ready { append(&missing,Memory_Scope_Job{{.Outcome,ai,oi},trace}) }
                }
                trace+=1
            }
        }
        memory_scope_trace(lookup,traces,missing[:],trace,progress)
        if cleanup_stopping(idx) { return }
    }
    related:=make([]bool,len(traces.sites),temp)
    for c in candidates {
        ai,oi:=c.allocation,c.outcome
        source:=&full.allocations[ai]; dest:=&o.allocations[ai]; x:=source.outcomes[oi]
        trace:=traces.rows[c.trace]; steps:=traces.steps[trace.first:][:trace.count]
        keep:=c.inside
        if !keep {
            for step in steps {
                if !step.crosses { continue }
                site:=traces.sites[step.site]
                if r.scope.kind==.Subtree {
                    // The same consuming procedure can receive unrelated
                    // allocations at two different call sites.
                    if step.call==r.scope.call || site==memory_scope_key(idx.call_sites[r.scope.call]) { keep=true; break }
                } else if r.scope.kind==.Entry {
                    if site.entry==r.scope.entry { keep=true; break }
                } else if r.entries[site.entry] || r.calls[step.call] { keep=true; break }
            }
        }
        if trace.limited { p.incomplete=true }
        if !keep { continue }
        for step in steps {
            if !related[step.site] { related[step.site]=true; p.context_sites[traces.sites[step.site]]=true }
        }
        if x.boundary>0 { p.context_sites[memory_scope_key(idx.boundaries[x.boundary-1].site)]=true }
        if x.lifetime.reset>0 { p.context_sites[memory_scope_key(idx.resets[x.lifetime.reset-1].site)]=true }
        selected[{ai,oi}]=len(dest.outcomes)
        if len(dest.outcomes)==0 {
            dest.fate=x.fate
            if source.order_limited { dest.order_limited=true; o.order_limited+=1 }
        } else if dest.fate!=x.fate { dest.fate=.Mixed }
        append(&dest.outcomes,x)
        if x.allocator>=0 { dest.allocators+={full.allocators[x.allocator].kind} }
    }

    // Retain the original allocation, allocator, owner and borrow IDs. Source
    // links and indexed effects use them even when some lists are empty.
    o.allocators=make([dynamic]Memory_Allocator,len(full.allocators))
    sources:=make(map[Source_Location]bool,temp)
    for group,i in full.allocators {
        g:=&o.allocators[i]; g^=group
        g.allocations={}; g.stores={}; g.resets={}; g.releases={}
        clear(&sources)
        for ai in group.allocations {
            for x in o.allocations[ai].outcomes {
                if x.allocator!=i { continue }
                append(&g.allocations,ai); sources[idx.allocations[ai].site.source]=true; break
            }
        }
        g.site_count=len(sources)
        for si in group.stores { if memory_scope_related(&p,idx,idx.stores[si].site) { append(&g.stores,si) } }
        for ri in group.releases { if memory_scope_related(&p,idx,idx.releases[ri].site) { append(&g.releases,ri) } }
        for ri in group.resets { if memory_scope_related(&p,idx,idx.resets[ri].site) { append(&g.resets,ri) } }
        if len(g.allocations)+len(g.stores)+len(g.resets)+len(g.releases)>0 { p.visible_allocators[i]=true }
    }
    o.owners=make([dynamic]Memory_Owner,len(full.owners))
    for original,i in full.owners {
        owner:=&o.owners[i]; owner^=original
        owner.stores={}; owner.allocators={}; owner.releases={}; owner.possible_releases={}; owner.unreleased_stores={}
        for si in original.stores {
            if !memory_scope_related(&p,idx,idx.stores[si].site) { continue }
            append(&owner.stores,si)
            if slice.contains(original.unreleased_stores[:],si) { append(&owner.unreleased_stores,si) }
            for gi in original.allocators {
                if slice.contains(o.allocators[gi].stores[:],si) { memory_append_unique(&owner.allocators,gi) }
            }
        }
        if len(owner.stores)==0 { continue }
        for ri in original.releases { if memory_scope_related(&p,idx,idx.releases[ri].site) { append(&owner.releases,ri) } }
        for ri in original.possible_releases { if memory_scope_related(&p,idx,idx.releases[ri].site) { append(&owner.possible_releases,ri) } }
        memory_owner_status(o,owner)
        if owner.has_context && owner.status==.Temp_Escape {
            owner.context_status=memory_stored_release_status(true,len(owner.unreleased_stores)>0,len(owner.releases)>0,len(owner.possible_releases)>0)
        }
    }
    clear(&sources)
    for key,loop in idx.loops {
        if r.entries[loop.entry] && (loop.summarized || idx.widened_loops[key]) { sources[key.source]=true }
    }
    o.summarized_loops=len(sources)
    for entry in idx.summarized_containers { if r.entries[entry] { p.summarized_containers+=1 } }
    partial_async:=make(map[int]bool,temp)
    o.procedures={}
    for src in full.procedures {
        if !r.entries[src.entry] { continue }
        proc_row:=src; proc_row.allocations={}; proc_row.call_results={}; proc_row.uses_temp=false
        proc_row.async_rows={}
        for i in src.async_rows {
            row:=full.async_lifetimes[i]
            if !r.calls[row.call] && !(r.scope.kind==.Entry && row.target==r.scope.entry) && r.scope.kind!=.Package { continue }
            append(&proc_row.async_rows,i)
            if row.limited { partial_async[row.call]=true }
        }
        clear(&sources)
        for ai in src.allocations {
            if len(o.allocations[ai].outcomes)==0 { continue }
            append(&proc_row.allocations,ai); sources[idx.allocations[ai].site.source]=true
            if .Temp in o.allocations[ai].allocators { proc_row.uses_temp=true }
        }
        proc_row.site_count=len(sources)
        for row in src.call_results {
            if oi,ok:=selected[{row.allocation,row.outcome_index}]; ok {
                append(&proc_row.call_results,Memory_Call_Result{row.allocation,row.outcome,oi})
                if row.outcome.fate==.Temp { proc_row.uses_temp=true }
            }
        }
        append(&o.procedures,proc_row)
    }
    o.async_limited=len(partial_async)
    for b,i in full.borrows {
        local:=memory_scope_site(r,idx,b.use)
        if r.calls[b.call] || local && (b.call==0 || r.scope.kind==.Package || r.scope.kind==.Entry && b.use.entry==r.scope.entry) {
            p.visible_borrows[i]=true
        }
    }
    o.warnings={}
    for w in full.warnings {
        item:=w
        if w.kind==.Unreleased {
            oi,ok:=selected[{w.allocation,w.outcome}]
            if !ok { continue }
            item.outcome=oi
        } else if w.kind==.No_Release {
            if len(o.owners[w.owner].unreleased_stores)==0 { continue }
        } else if w.borrow_row>0 {
            if !p.visible_borrows[w.borrow_row-1] { continue }
        } else if w.ordered_call!=0 {
            if !r.calls[w.ordered_call] { continue }
        } else if !memory_scope_related(&p,idx,w.site) { continue }
        append(&o.warnings,item)
    }
    memory_count_partial_rows(idx,o,&p)
    memory_scope_types(&p,idx)
    return
}

// Count once per projection. The UI checks these totals every frame.
memory_count_partial_rows :: proc(idx:^Cleanup_Index,o:^Memory_Overview,p:^Memory_Projection=nil) {
    o.ownership_limited=0; o.borrow_limited=0
    for row in idx.ownership {
        if row.limited && (p==nil || memory_scope_related(p,idx,row.site)) { o.ownership_limited+=1 }
    }
    for row,i in o.borrows {
        if row.limited && (p==nil || p.visible_borrows[i]) { o.borrow_limited+=1 }
    }
}

memory_scope_types :: proc(p:^Memory_Projection,idx:^Cleanup_Index) {
    t:=&p.types
    t.records=make([dynamic]Memory_Record,len(idx.type_memory.records))
    t.fields=make([dynamic]Memory_Type_Field,len(idx.type_memory.fields))
    for f,i in idx.type_memory.fields {
        dest:=&t.fields[i]; dest^=f
        dest.writes={}; dest.nested_writes={}; dest.releases={}
        for wi in f.writes { if memory_scope_related(p,idx,t.writes[wi].site) { append(&dest.writes,wi) } }
        for n in f.nested_writes { if memory_scope_related(p,idx,t.writes[n.write].site) { append(&dest.nested_writes,n) } }
        for ri in f.releases { if memory_scope_related(p,idx,idx.releases[ri].site) { append(&dest.releases,ri) } }
    }
    for src,i in idx.type_memory.records {
        dest:=&t.records[i]; dest.entry=src.entry
        for fi in src.fields {
            f:=&t.fields[fi]
            if len(f.writes)+len(f.nested_writes)+len(f.releases)>0 { append(&dest.fields,fi) }
        }
    }
}
