package engine

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

// The project memory overview groups the cleanup index by allocator. Each
// allocator lists the allocation sites it can reach, its resets, the
// persistent fields and globals that store its memory, and explicit releases.
// Owners invert that view: one row per persistent slot. Every allocation site
// also gets a fate, and each procedure a summary of what it allocates and
// releases.
Memory_Allocator_Kind :: enum { Temp, Arena, Context, Caller, External }
Memory_Allocator :: struct {
    kind:Memory_Allocator_Kind,
    label,qualified_label:string,
    site:Cleanup_Site, has_site:bool,
    allocations,resets,stores,releases:[dynamic]int, // indices into the cleanup index
    site_count:int,
    seeds:[]int,
    effects:map[int]Memory_Release_Effect,
    free_mode:Cleanup_Free_Mode,
    identity,backing_allocator,internals_allocator:int,
    interface:^Allocator_Interface,
    caps:Allocator_Capabilities,
}
memory_allocator_display :: proc(a:Memory_Allocator)->string { return a.qualified_label if a.qualified_label!="" else a.label }
Memory_Owner_Status :: enum { Temp_Escape, No_Release, Partial_Release, Possibly_Released, Released, Arena, Caller }
Memory_Owner :: struct {
    slot:int, label:string, status:Memory_Owner_Status,
    context_status:Memory_Owner_Status, has_context:bool,
    stores,releases,possible_releases:[dynamic]int, // indices into Cleanup_Index.stores and .releases
    unreleased_stores:[dynamic]int, // stores with a context allocation lacking release evidence
    allocators:[dynamic]int,      // indices into Memory_Overview.allocators
}
// An effective individual free can retire an allocation before its allocator
// resets. Ambiguous frees carry their own fate. The remaining fates describe
// the allocator, a persistent store, an escape, or an unreleased allocation.
Memory_Fate :: enum { Temp, Arena, Released, Possibly_Released, Stored, Handed_Off, Unreleased, Mixed, Unresolved, Transferred }
Memory_Call_Path :: struct { call:int, outer:^Memory_Call_Path }
Memory_Outcome :: struct {
    allocator,call:int, // call 0 refers to the allocation site
    boundary:int, // one-based external outcome, with its own predicate and evidence
    replacement:int, // one-based index of the assignment losing the last local reference
    fate:Memory_Fate, result:string, path:^Memory_Call_Path, limited:bool,
    lifetime:Memory_Lifetime_Evidence,
}
Memory_Allocation :: struct { allocators:bit_set[Memory_Allocator_Kind], fate:Memory_Fate, outcomes:[dynamic]Memory_Outcome, order_limited:bool }
Memory_Call_Result :: struct { allocation:int, outcome:Memory_Outcome, outcome_index:int }
Memory_Procedure :: struct {
    entry,site_count:int,
    indirect,async_rows,boundaries:[dynamic]int,
    allocations,releases,possible_releases:[dynamic]int, // indices into the cleanup index, sited in this procedure
    call_results:[dynamic]Memory_Call_Result, // receiving calls that distinguish different fates
    frees:[dynamic]string,             // parameters it releases, directly or through a callee
    returns_memory,takes_allocator,uses_temp:bool,
}
// Most actionable first.
Memory_Warning_Kind :: enum { Use_After_Free, Double_Free, Allocator_Mismatch, Temp_Escape, Arena_Release, Possible_Release, Unreleased, No_Release, Context_Result, Async_Lifetime, Boundary_Cleanup }
Memory_Warning :: struct {
    kind:Memory_Warning_Kind,
    boundary:int,
    async_row,borrow_row:int, // borrow row is one-based
    possible:bool, // the earlier release depends on a condition at this call
    prior_iteration:bool, // release on an earlier execution of a summarized visit
    backing_access:bool,
    site:Cleanup_Site,           // where the problem shows
    related:Cleanup_Site, has_related:bool, // the earlier release, for example
    owner,allocator,allocation:int, // -1 when not applicable
    reset_subject:Memory_Reset_Subject,
    backing_move:bool,
    outcome,earlier_release,second_release:int,
    ordered_steps:[]Memory_Evidence_Step,
    ordered_call:int, ordered_fate:Memory_Fate,
    condition:Cleanup_Predicate, // overlap of the hazardous release and observation
}
Memory_Reset_Subject_Kind :: enum { None, Allocation, Store, Release }
Memory_Reset_Subject :: struct { kind:Memory_Reset_Subject_Kind, index:int }
Memory_Reset_Evidence :: struct { confirmed,possible:[dynamic]int, limited:bool }
Memory_Overview :: struct {
    borrows:[dynamic]Memory_Borrow,
    async_lifetimes:[dynamic]Memory_Async_Lifetime,
    allocators:[dynamic]Memory_Allocator,
    owners:[dynamic]Memory_Owner,
    allocations:[dynamic]Memory_Allocation, // parallel to Cleanup_Index.allocations
    procedures:[dynamic]Memory_Procedure,
    warnings:[dynamic]Memory_Warning,
    bookkeeping:[dynamic]Allocator_Bookkeeping,
    release_routes:[]Allocator_Release_Route,
    release_effects:[]Memory_Release_Effect, // also covers incoming storage without an indexed allocation
    limited,interrupted:bool,
    summarized_loops:int,
    async_limited:int, // distinct launch records with partial lifetime evidence
    borrow_limited,ownership_limited:int,
    order_limited:int, // allocation searches truncated while ordering synchronous effects
}

memory_slot_label :: proc(key:string) -> string {
    label:=key
    if at:=strings.last_index(label,"::"); at>=0 { label=label[at+2:] }
    return label
}
memory_append_unique :: proc(list:^[dynamic]int,value:int) {
    for item in list { if item==value { return } }
    append(list,value)
}
// Code at `later` can run after code at `earlier` in the same procedure:
// their branch arms are compatible, and no arm containing `earlier` but not
// `later` has already left: by returning, or by a break or continue out of a
// loop body that still contains `later`.
memory_runs_after :: proc(idx:^Cleanup_Index,earlier,later:Cleanup_Site) -> bool {
    if earlier.entry!=later.entry || later.order<=earlier.order || !cleanup_compatible(idx,earlier.path,later.path) { return false }
    // One defer registration runs once. Its traces at two alternative exits
    // cannot form a release/use pair, even when both refer to the same backing.
    if earlier.defer_run.registration!=0 && earlier.defer_run.registration==later.defer_run.registration &&
       earlier.defer_run.execution!=later.defer_run.execution { return false }
    for p:=earlier.path;p!=0;p=idx.paths[p].parent {
        exit,left:=idx.exits[p]
        if !left || cleanup_dominates(idx,p,later.path) { continue }
        if exit<0 { return false }
        if cleanup_dominates(idx,exit,later.path) {
            visit:=idx.paths[exit].iteration
            if visit==0 { return false }
            for it:=idx.paths[later.path].iteration;it!=0;it=idx.iterations[it].loop.parent {
                if it==visit { return false }
            }
        }
    }
    return true
}
// Known reads can name the same storage through different expressions,
// including the fields of a shallow copy. For unresolved shared storage,
// require the same expression within the procedure.
memory_same_target :: proc(idx:^Cleanup_Index,value:int,label:string,other_value:int,other_label:string) -> bool {
    // Two reads of different range elements can resolve to the same field
    // summary. That shared field alone cannot establish a repeated release.
    if a,b:=idx.range_values[value],idx.range_values[other_value]; a!=0 && b!=0 && a!=b && idx.iterations[a].loop==idx.iterations[b].loop { return false }
    value,other_value:=value,other_value
    if version,ok:=idx.field_origin[value]; ok { value=version }
    if version,ok:=idx.field_origin[other_value]; ok { other_value=version }
    if value==0 || value!=other_value { return false }
    _,field:=idx.field_slot[value]
    return !idx.shared[value] && !field || label==other_label
}

// Conditions under which two backing values selected by the program can
// refer to the same storage. The choice graph contains only earlier values.
memory_backing_match :: proc(idx:^Cleanup_Index,a,b:int,memo:^map[[2]int]Cleanup_Predicate) -> Cleanup_Predicate {
    a:=idx.field_origin[a] if a in idx.field_origin else a
    b:=idx.field_origin[b] if b in idx.field_origin else b
    if a==0 || b==0 { return GUARD_FALSE }
    if a==b { return GUARD_UNKNOWN if idx.shared[a] || a in idx.field_slot else GUARD_TRUE }
    key:=[2]int{min(a,b),max(a,b)}
    if guard,ok:=memo^[key]; ok { return guard }
    choice,ok:=idx.backing_choices[a]; other:=b
    if !ok { choice,ok=idx.loop_choices[a] }
    if !ok { choice,ok=idx.backing_choices[b]; other=a }
    if !ok { choice,ok=idx.loop_choices[b] }
    if !ok { return GUARD_FALSE }
    // A field origin may feed back through a loop or call.
    memo^[key]=GUARD_UNKNOWN
    guard:=GUARD_FALSE
    for value,i in choice.value {
        overlap:=memory_backing_match(idx,value,other,memo)
        guard=cleanup_or(&idx.conditions,guard,cleanup_and(&idx.conditions,choice.guard[i],overlap))
    }
    memo^[key]=guard
    return guard
}

memory_target_guard :: proc(idx:^Cleanup_Index,release:Cleanup_Release,value:int,label:string,backing:bool,memo:^map[[2]int]Cleanup_Predicate) -> Cleanup_Predicate {
    if memory_same_target(idx,release.value,release.site.label,value,label) { return release.guard }
    if value in idx.loop_choices || release.value in idx.loop_choices || backing && (value in idx.backing_choices || release.value in idx.backing_choices) {
        return cleanup_and(&idx.conditions,release.guard,memory_backing_match(idx,release.value,value,memo))
    }
    return GUARD_FALSE
}
memory_value_seeds :: proc(seeds:^[dynamic]int,value:int,all_layers:=true) {
    if value==0 { return }
    stop:=CLEANUP_VALUE_LAYERS if all_layers else 2
    for layer in 1..<stop { append(seeds,cleanup_fact(value,layer)) }
}

// A matched call path is also a path in the plain graph. Exclude values
// that cannot occur on any path to an observation (or from an allocation)
// before running the more expensive matched search over field versions.
memory_graph_slice :: proc(edges:Cleanup_Graph,seeds:[]int,highest:int,measure_names:=false) -> []bool {
    reached:=make([]bool,highest+1)
    memory_extend_slice(edges,seeds,reached,measure_names)
    return reached
}

// Existing bits must already be closed under these same edges.
memory_extend_slice :: proc(edges:Cleanup_Graph,seeds:[]int,reached:[]bool,measure_names:=false,idx:^Cleanup_Index=nil) {
    if u64(len(reached))<=u64(max(u32)) { memory_slice_queue(u32,edges,seeds,reached,measure_names,idx) }
    else { memory_slice_queue(int,edges,seeds,reached,measure_names,idx) }
}

memory_slice_queue :: proc($ID:typeid,edges:Cleanup_Graph,seeds:[]int,reached:[]bool,measure_names:bool,idx:^Cleanup_Index=nil) {
    queue:=make([dynamic]ID,runtime.heap_allocator())
    defer delete(queue)
    for seed in seeds {
        if seed!=0 && !reached[seed] { reached[seed]=true; append(&queue,ID(seed)) }
    }
    for head:=0;head<len(queue);head+=1 {
        if idx!=nil && head%4096==0 && cleanup_stopping(idx) { return }
        links:=cleanup_edges(edges,int(queue[head]))
        for arc in links.arcs {
            to:=cleanup_bound(links,arc).to
            if !reached[to] { reached[to]=true; append(&queue,ID(to)) }
        }
    }
    if measure_names { bench_add(.name_slice_values,len(queue)) }
}

// Ignore call matching for this inexpensive forward pass. Every real path
// still appears here, but a scalar allocation cannot arrive at a store as
// a map key unless a containment edge put it there. Backward store queries
// can skip the many impossible nesting roles before exploring any callers.
memory_allocation_roles :: proc(idx:^Cleanup_Index,roots:[]int) -> []u8 {
    if memory_roles_fit_u32(idx.next) { return memory_role_queue(u32,idx,roots) }
    return memory_role_queue(int,idx,roots)
}

// Check the largest possible layered fact before narrowing, without
// multiplying an unchecked value. Node and evidence IDs stay native.
memory_roles_fit_u32 :: proc(highest:int)->bool {
    return highest>=0 && u64(highest)<=(u64(max(u32))-(CLEANUP_LAYERS-1))/CLEANUP_LAYERS
}

memory_role_queue :: proc($ID:typeid,idx:^Cleanup_Index,roots:[]int)->[]u8 {
    roles:=make([]u8,idx.next+1)
    work:=make([dynamic]ID,runtime.heap_allocator())
    defer delete(work)
    for root in roots {
        if roles[root]==0 { roles[root]=1<<1; append(&work,ID(cleanup_fact(root,1))) }
    }
    for head:=0;head<len(work);head+=1 {
        if head%4096==0 && cleanup_stopping(idx) { break }
        fact:=int(work[head])
        edges:=cleanup_edges(idx.forward,cleanup_fact_value(fact))
        for arc in edges.arcs {
            edge:=cleanup_bound(edges,arc)
            layers,count:=cleanup_layers_after(edge.kind,fact%CLEANUP_LAYERS,false)
            for i in 0..<count {
                bit:=u8(1)<<uint(layers[i])
                if roles[edge.to] & bit==0 {
                    roles[edge.to]|=bit
                    append(&work,ID(cleanup_fact(edge.to,layers[i])))
                }
            }
        }
    }
    return roles
}

memory_stored_release_status :: proc(has_context,missing,released,possible:bool) -> Memory_Owner_Status {
    if missing && (released || possible) { return .Partial_Release }
    if possible { return .Possibly_Released }
    if released { return .Released }
    return .No_Release if has_context else .Arena
}

// Owner matching consumes a set of fates, not the individual caller rows.
// When the first trace state is already terminal, no caller transition or
// guard binding is necessary. Keep all other cases on the full solver.
memory_owner_fates :: proc(s:^Cleanup_Search,callers:map[int][dynamic]int,entry,group:int,
                           graphs:Memory_Trace_Graphs,frames:Memory_Trace_Frames,cache:^Memory_Trace_Cache=nil)->(result:bit_set[Memory_Fate]) {
    if len(frames[.Allocator])==0 || len(frames[.Owner])==0 { return }
    fate,terminal:=memory_terminal_fate(frames,.Context,true)
    if terminal && (slice.contains(frames[.Allocator],0) || slice.contains(frames[.Owner],0)) {
        bench_add(.owner_terminal,1)
        return {fate}
    }
    for x in memory_trace_outcomes(s,callers,entry,group,.Context,true,graphs,frames,false,cache=cache) { result+={x.fate} }
    return
}

memory_owner_releases :: proc(s:^Cleanup_Search,o:^Memory_Overview,stored:^Cleanup_Origins,effects:[]Memory_Release_Effect,
                               groups:[]Memory_Release_Group,callers:map[int][dynamic]int,
                               inputs:^Memory_Search_Inputs,outputs:[]mem.Dynamic_Arena) {
    if len(o.owners)==0 { return }
    idx:=s.index
    persistent:=context.allocator
    work:mem.Dynamic_Arena
    mem.dynamic_arena_init(&work,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&work)
    temp:=mem.dynamic_arena_allocator(&work)

    // Look up only the allocations that can reach a persistent store.
    facts:=make(map[int]int)
    roots:[dynamic]int
    for a,i in idx.allocations {
        if _,ok:=stored.frames[i]; ok { facts[cleanup_fact(a.value,1)]=i; append(&roots,a.value) }
    }
    origin_clock:=bench_now()
    from_store_allocations:=memory_allocation_roles(idx,roots[:])
    owner_rows:=Cleanup_Transfers{index=idx,family=.Owner,roles=from_store_allocations,facts=facts}
    exact_rows:=Cleanup_Transfers{index=idx,family=.Owner_Exact,roles=from_store_allocations,facts=facts}
    defer cleanup_transfer_destroy(&owner_rows)
    defer cleanup_transfer_destroy(&exact_rows)
    query:=Cleanup_Origin_Query{facts=facts,allocator=persistent}
    options:=Cleanup_Flow_Options{backward=true,roles=from_store_allocations,origins=&query}
    releases:=make([]Cleanup_Origins,len(idx.releases))
    exact_releases:=make([]Cleanup_Origins,len(idx.releases))
    Release_Path :: struct { site:int, exact,possible:[]int }
    by_allocation:=make([][dynamic]Release_Path,len(idx.allocations))
    by_evidence:=make(map[int]int)
    // Store lists contain each index once, in scan order. Invert them
    // without changing allocator order or coalescing allocator identities.
    groups_by_store:=make([][dynamic]int,len(idx.stores))
    for &g,gi in groups {
        if g.mode==.Bulk_Only { continue }
        for si in g.allocator.stores { append(&groups_by_store[si],gi) }
    }
    released_by:=make([]int,len(idx.releases))
    possible_by:=make([]int,len(idx.releases))
    context.allocator=temp
    for release,i in idx.releases {
        if release.evidence==0 { continue }
        if effects[i]!=.Effective && effects[i]!=.Possible { continue }
        if from_store_allocations[release.evidence] & (1<<1)==0 { continue }
        if cleanup_stopping(idx) { return }
        // Only the evidence value varies between origin queries. Keep the
        // two receiver policies separate and apply each site's effects later.
        if prior,ok:=by_evidence[release.evidence]; ok {
            releases[i]=releases[prior]; exact_releases[i]=exact_releases[prior]
            bench_add(.owner_origin_reused,1)
        } else {
            by_evidence[release.evidence]=i
            mem.dynamic_arena_reset(&work)
            seed:=cleanup_fact(release.evidence,1)
            _=cleanup_transfer_flow(&owner_rows,s,[]int{seed},&query)
            if len(query.result.frames)==0 { continue }
            releases[i]=query.result; exact_releases[i]=query.result
            if len(idx.uncertain_receiver)>0 {
                _=cleanup_transfer_flow(&exact_rows,s,[]int{seed},&query)
                exact_releases[i]=query.result
            }
        }
        for alloc,frames in releases[i].frames {
            list:=&by_allocation[alloc]; list.allocator=persistent
            append(list,Release_Path{i,memory_frames(&exact_releases[i],alloc),frames[:]})
        }
    }
    cleanup_transfer_destroy(&owner_rows)
    cleanup_transfer_destroy(&exact_rows)
    bench_end(.owner_release_origins,origin_clock)
    // Build a shared summary only after repeated store searches have done
    // enough work to pay for it. Small overviews keep the direct traversal.
    remaining:=0
    for owner in o.owners { remaining+=len(owner.stores) }
    summary_arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&summary_arena,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&summary_arena)
    store_work:=0
    summaries:Cleanup_Store_Summaries
    attempted:=false
    query.allocator=temp
    sample:=0
    if remaining>=8 { query.sample=&sample }
    // Without a shared summary, each remaining store runs the same direct
    // search, independent of the others. Those run together, in store order.
    common:Cleanup_Common_Origins
    prepared:[]Memory_Search_Result
    use_prepared:=false
    next_prepared:=0
    for &owner,oi in o.owners {
        if cleanup_stopping(idx) { return }
        context_effects:bit_set[Memory_Release_Effect]
        slice.sort(owner.stores[:])
        for si,j in owner.stores {
            mem.dynamic_arena_reset(&work)
            payload:[dynamic]int
            memory_value_seeds(&payload,idx.stores[si].value)
            if !attempted && store_work>=CLEANUP_STORE_TRIGGER_WORK && remaining>=8 {
                attempted=true; query.sample=nil
                bt_store_prepare:=bench_now()
                cleanup_index_store_frames(s,o.owners[oi:],j,options,&summaries,mem.dynamic_arena_allocator(&summary_arena))
                bench_end(.store_prepare,bt_store_prepare)
                if cleanup_stopping(idx) { return }
                if summaries.ready { bench_add(.store_summary_ready,1); query.store_frames=&summaries }
                else {
                    store_inputs:=inputs^; store_inputs.store_facts=facts; store_inputs.store_roles=from_store_allocations
                    bt_store_common:=bench_now()
                    common=cleanup_common_origins(s,options,sample,o.owners[oi:],j,mem.dynamic_arena_allocator(&summary_arena))
                    bench_end(.store_common,bt_store_common)
                    store_inputs.common=&common
                    bt_store_batch:=bench_now()
                    prepared=memory_prepare_store_searches(s,&store_inputs,o.owners[oi:],j,outputs,persistent)
                    bench_end(.store_batch,bt_store_batch)
                    if cleanup_stopping(idx) { return }
                    use_prepared=true
                }
            }
            remaining-=1
            query_clock:=bench_now()
            if use_prepared {
                result:=prepared[next_prepared]; next_prepared+=1
                query.result=result.origins; s.limited=s.limited || result.limited
            } else { _=cleanup_flow(s,idx.backward,payload[:],options) }
            if !attempted { store_work=min(store_work+query.visited,CLEANUP_STORE_TRIGGER_WORK) }
            bench_lap(.store_queries,&query_clock)
            bench_add(.owner_stores,1); bench_add(.owner_group_checks,len(groups_by_store[si]))
            transitions:=Memory_Trace_Cache{allocator=temp}
            missing_store:=false
            for gi in groups_by_store[si] {
                g:=&groups[gi]
                is_context:=g.allocator.kind==.Context || g.allocator.kind==.External
                bench_add(.owner_candidates,len(query.result.frames))
                for alloc in query.result.frames {
                    if g.excluded[alloc] { continue }
                    a:=idx.allocations[alloc]
                    graphs:=#partial Memory_Trace_Graphs{.Allocator=&g.origins,.Owner=&query.result}
                    frames:=#partial Memory_Trace_Frames{.Allocator=memory_frames(&g.origins,a.arena),.Owner=memory_frames(&query.result,alloc),
                        .Store=MEMORY_OPEN_FRAME[:]}
                    if len(frames[.Allocator])==0 { continue }
                    sites:=by_allocation[alloc]
                    bench_add(.owner_release_pairs,len(sites))
                    for path in sites {
                        ri:=path.site
                        effect,found:=g.effects[ri]
                        if !found || effect!=.Effective && effect!=.Possible { continue }
                        frames[.Release]=nil
                        if ri in idx.ownership_targets && g.index>=0 { effect=o.allocators[g.index].effects[ri] }
                        if effect==.Effective {
                            graphs[.Release]=&exact_releases[ri]; frames[.Release]=path.exact
                        }
                        graphs[.Possible]=&releases[ri]; frames[.Possible]=path.possible
                        fates:=memory_owner_fates(s,callers,a.site.entry,g.index,graphs,frames,&transitions)
                        if .Released in fates {
                            if released_by[ri]!=oi+1 { append(&owner.releases,ri); released_by[ri]=oi+1 }
                            if is_context { context_effects+={.Effective} }
                        }
                        if .Possibly_Released in fates {
                            if possible_by[ri]!=oi+1 { append(&owner.possible_releases,ri); possible_by[ri]=oi+1 }
                            if is_context { context_effects+={.Possible} }
                        }
                    }
                    if missing_store || !is_context { continue }
                    graphs[.Release]=&g.released; frames[.Release]=memory_frames(&g.released,alloc)
                    graphs[.Possible]=&g.possible; frames[.Possible]=memory_frames(&g.possible,alloc)
                    missing_store=.Stored in memory_owner_fates(s,callers,a.site.entry,g.index,graphs,frames,&transitions)
                }
            }
            bench_end(.owner_matching,query_clock)
            if missing_store { append(&owner.unreleased_stores,si) }
        }
        owner.context_status=memory_stored_release_status(true,len(owner.unreleased_stores)>0,.Effective in context_effects,.Possible in context_effects)
        slice.sort(owner.releases[:])
        slice.sort(owner.possible_releases[:])
    }
}

// The direct store searches for owners[0].stores[first:] and every later
// owner's stores, in the order memory_owner_releases visits them.
memory_prepare_store_searches :: proc(s:^Cleanup_Search,inputs:^Memory_Search_Inputs,owners:[]Memory_Owner,first:int,
                                      outputs:[]mem.Dynamic_Arena,out:mem.Allocator) -> []Memory_Search_Result {
    context.allocator=out
    // In this batch all queries have identical roles, origin facts, common
    // coverage, direction and budget. Only the complete payload seed vector
    // varies, and memory_value_seeds derives it solely from the value ID.
    tasks:[dynamic]Memory_Search_Task
    by_value:map[int]int
    order,all_seeds:[dynamic]int
    for &owner,i in owners {
        if i>0 { slice.sort(owner.stores[:]) }
        for si in owner.stores[first if i==0 else 0:] {
            value:=s.index.stores[si].value
            if prior,ok:=by_value[value]; ok { append(&order,prior); continue }
            by_value[value]=len(tasks); append(&order,len(tasks))
            seeds:[dynamic]int
            memory_value_seeds(&seeds,value)
            append(&all_seeds,..seeds[:])
            append(&tasks,Memory_Search_Task{query=.Store,seeds=seeds[:],owner=si})
        }
    }
    bench_add(.store_reused,len(order)-len(tasks))
    clock:=bench_now()
    plan:=cleanup_compile_stores(s.index,all_seeds[:],inputs.store_roles,inputs.store_facts,inputs.common.covered)
    defer cleanup_destroy_store_plan(&plan)
    bench_end(.store_plan,clock)
    batch:=inputs^; batch.store_plan=&plan
    results:=memory_run_searches(&batch,tasks[:],outputs,s.first_state,nil)
    // Merge once before sharing. The union's lists must survive each
    // owner's per-store scratch reset, and remain immutable during matching.
    for task,i in tasks {
        if cleanup_stopping(s.index) { return nil }
        if cleanup_common_applies(inputs.common,task.seeds) { cleanup_merge_origins(&results[i].origins,&inputs.common.origins) }
    }
    ordered:=make([]Memory_Search_Result,len(order))
    for source,i in order { ordered[i]=results[source] }
    return ordered
}

memory_overview :: proc(idx:^Cleanup_Index,c:^Catalog,order_budget:=MEMORY_ORDER_WORK_LIMIT,progress:^Memory_Progress=nil,prepared:^Memory_Evidence_Index=nil) -> Memory_Overview {
    if cleanup_stopping(idx) { return {limited=true,interrupted=true} }
    overview_clock:=bench_now(); defer bench_end(.overview,overview_clock)
    phase_clock:=overview_clock
    memory_progress_begin(progress,.Preparing_Analysis)
    out:=context.allocator
    o:=Memory_Overview{allocators=make([dynamic]Memory_Allocator,out),owners=make([dynamic]Memory_Owner,out),
        allocations=make([dynamic]Memory_Allocation,len(idx.allocations),out),procedures=make([dynamic]Memory_Procedure,out),
        warnings=make([dynamic]Memory_Warning,out)}
    scratch:mem.Dynamic_Arena
    backing:Bench_Backing
    blocks:=bench_backing(&backing)
    when MEMORY_BENCH { defer bench_release(&backing) }
    mem.dynamic_arena_init(&scratch,blocks,blocks)
    defer mem.dynamic_arena_destroy(&scratch)
    when MEMORY_BENCH { defer { bench_storage.overview=bench_region(&backing) } }
    context.allocator=mem.dynamic_arena_allocator(&scratch)

    names:=make(map[int]string)
    for key,id in idx.names { names[id]=key }
    s:=Cleanup_Search{index=idx,first_state=make([]int,idx.next+1)}

    allocator_clock:=bench_now()
    // Per group: releases whose memory needs the allocating allocator back
    // (not a dynamic array, map, or Builder, which record their own), and
    // releases whose allocator argument this group's allocator reaches.
    Group :: Memory_Release_Group
    groups:[dynamic]Group
    new_group :: proc(groups:^[dynamic]Group,kind:Memory_Allocator_Kind,label:string,out:mem.Allocator) -> ^Group {
        append(groups,Group{allocator={kind=kind,label=label,backing_allocator= -1,internals_allocator= -1,
            allocations=make([dynamic]int,out),resets=make([dynamic]int,out),stores=make([dynamic]int,out),releases=make([dynamic]int,out)},
            strict=make(map[int]bool),uses=make(map[int]bool),index=-1})
        return &groups[len(groups)-1]
    }
    temp:=new_group(&groups,.Temp,"context.temp_allocator",out)
    temp.allocator.identity=idx.temp_allocator
    append(&temp.seeds,cleanup_fact(idx.temp_allocator,0))
    for id in cleanup_ordered_slots(idx.thread_temps,context.allocator) {
        site:=idx.thread_temps[id]
        label:=fmt.aprintf("%s temp (started by %s, line %d)",site.label,c.entries[site.entry].name,site.source.line,allocator=out)
        g:=new_group(&groups,.Temp,label,out)
        g.allocator.identity=id; g.allocator.site=site; g.allocator.has_site=true
        append(&g.seeds,cleanup_fact(id,0))
    }

    // An allocator object passed on to helpers stays one arena: list only
    // the values that no other allocator object flows into.
    arenas:=make([dynamic]int)
    for id in idx.arena_values { if !cleanup_native_temp(idx,id) { append(&arenas,id) } }
    slice.sort(arenas[:])
    ancestry:=Cleanup_Transfers{index=idx,family=.Ancestors}
    for id in arenas {
        ancestors:=cleanup_transfer_flow(&ancestry,&s,[]int{cleanup_fact(id,0)},profile=.Ancestors,owner=id)
        derived:=false
        for fact in ancestors {
            other:=cleanup_fact_value(fact)
            if fact%CLEANUP_LAYERS==0 && other!=id && idx.arena_values[other] { derived=true; break }
        }
        if derived { continue }
        label:=""; site,has_site:=idx.arena_sites[id]
        // Fields of a typed receiver name the arena by type; others keep
        // the expression from the allocator constructor.
        if key,named:=names[id]; named && !strings.has_prefix(key,"#") { label=memory_slot_label(key) } else if has_site { label=site.label }
        g:=new_group(&groups,.Arena,label,out); g.allocator.site=site; g.allocator.has_site=has_site
        g.allocator.identity=id; g.mode=idx.individual_free[id]
        append(&g.seeds,cleanup_fact(id,0))
    }

    cleanup_transfer_destroy(&ancestry)
    // The context allocator a procedure receives from outside the project:
    // the heap by default, unless an unindexed caller overrides it.
    for id in cleanup_ordered_slots(idx.boundary_domains,context.allocator) {
        label:=idx.boundary_domains[id]
        g:=new_group(&groups,.External,label,out); g.allocator.identity=id; g.mode=.Individual
        append(&g.seeds,cleanup_fact(id,0))
    }
    context_group:=new_group(&groups,.Context,"context.allocator",out)
    context_group.allocator.identity=idx.heap_allocator; context_group.mode=.Individual
    append(&context_group.seeds,cleanup_fact(idx.heap_allocator,0))
    for ambient in idx.ambients { if len(cleanup_edges(idx.backward,ambient).arcs)==0 { append(&context_group.seeds,cleanup_fact(ambient,0)) } }
    slice.sort(context_group.seeds[1:])
    context_values:Cleanup_Reached
    referenced:=make(map[int]bool)
    for id in cleanup_ordered_slots(idx.interfaces,context.allocator) {
        info:=idx.interfaces[id]
        kind:=Memory_Allocator_Kind.Caller
        root:=info.storage
        if root==idx.heap_allocator { kind=.Context }
        else if cleanup_native_temp(idx,root) { kind=.Temp }
        else if idx.arena_values[root] { kind=.Arena }
        label:=fmt.aprintf("%s · %s.%s",info.kind,c.entries[info.site.entry].name,info.site.label,allocator=out)
        g:=new_group(&groups,kind,label,out); g.allocator.site=info.site; g.allocator.has_site=true
        g.allocator.interface=info; g.allocator.identity=id; g.mode=allocator_free_mode(info.caps[.Free])
        append(&g.seeds,cleanup_fact(id,0))
        for source in info.parents { referenced[source]=true }
        for source in info.metadata { referenced[source]=true }
    }

    if idx.external_backing_context!=0 && referenced[idx.external_backing_context] {
        ambient:=new_group(&groups,.Caller,"Caller’s context.allocator (heap by default)",out)
        ambient.allocator.identity=idx.external_backing_context; ambient.mode=.Unspecified
    }

    // Every allocation moves from its allocator to its value. One search per
    // allocator then finds its allocations (layer 0) and where their memory
    // goes, returning through only the calls that passed it in.
    allocates,strict_allocates:=make(map[int][dynamic]int),make(map[int][dynamic]int)
    observations,origins:[dynamic]int
    allocator_facts,allocation_facts:=make(map[int]int),make(map[int]int)
    for alloc,i in idx.allocations {
        allocator_facts[cleanup_fact(alloc.arena,0)]=alloc.arena; allocation_facts[cleanup_fact(alloc.value,1)]=i
        append(&observations,alloc.arena); append(&origins,alloc.value)
        list:=allocates[alloc.arena]; append(&list,alloc.value); allocates[alloc.arena]=list
        if !alloc.owns_allocator { list:=strict_allocates[alloc.arena]; append(&list,alloc.value); strict_allocates[alloc.arena]=list }
    }
    for _,info in idx.interfaces { append(&observations,info.backing,info.internals) }
    for reset in idx.resets { append(&observations,reset.arena) }
    for store in idx.stores { append(&observations,store.value) }
    for release in idx.releases { append(&observations,release.value,release.allocator) }
    for result in idx.results { append(&observations,result) }
    bench_lap(.allocator_groups,&allocator_clock)
    observed:=make([]bool,idx.next+1)
    for value in observations { observed[value]=true }
    results:=[dynamic]int{}
    for result in idx.results { append(&results,result) }
    release_values:=[dynamic]int{}
    for release in idx.releases { append(&release_values,release.value) }
    slices:=memory_allocator_slices(idx,{observations[:],results[:],release_values[:]})
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    to_site,to_result,to_release:=slices[0],slices[1],slices[2]
    // Allocating storage adds an allocator-to-value transition outside the
    // ordinary edges. Include its allocator ancestors in the strict search.
    for alloc in idx.allocations {
        if !alloc.owns_allocator && to_release[alloc.value] { append(&release_values,alloc.arena) }
    }
    strict_relevant:=slice.clone(to_release)
    memory_extend_slice(idx.backward,release_values[:],strict_relevant,idx=idx)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    bench_lap(.allocator_slices,&allocator_clock)
    callers:=memory_callers(idx)
    transitions:=Memory_Trace_Cache{allocator=context.allocator}
    // A formal with no indexed caller has a contract, but its default is
    // only used when a real caller omits that argument.
    allocator_procedures:=make(map[int]bool)
    for id in cleanup_ordered_slots(idx.allocator_parameters,context.allocator) {
        param:=idx.allocator_parameters[id]
        allocator_procedures[param.site.entry]=true
        if !to_site[id] || param.site.entry in callers { continue }
        entry:=&c.entries[param.site.entry]
        label:=fmt.aprintf("Caller-supplied allocator · %s.%s",entry.name,param.site.label,allocator=out)
        if param.default_value!="" { label=fmt.aprintf("%s · defaults to %s",label,param.default_value,allocator=out) }
        g:=new_group(&groups,.Caller,label,out)
        g.allocator.identity=id; g.mode=.Unspecified; g.allocator.site=param.site; g.allocator.has_site=true
        append(&g.seeds,cleanup_fact(id,0))
    }
    from_allocation:=memory_allocation_roles(idx,origins[:])
    bench_lap(.allocator_roles,&allocator_clock)
    // Run every group's allocator searches first, possibly on several workers,
    // then apply them in group order. A limited search makes every later
    // group repeat its search with strict allocations, as before.
    bench_lap(.preparation,&phase_clock)
    memory_progress_begin(progress,.Allocators,2*len(groups))
    inputs:=Memory_Search_Inputs{index=idx,allocates=allocates,strict_allocates=strict_allocates,allocator_facts=allocator_facts,
        to_site=to_site,strict_relevant=strict_relevant,to_result=to_result,observed=observed}
    inputs.allocator_plan=memory_allocator_plan(&inputs,len(groups))
    defer memory_free_allocator_plan(&inputs.allocator_plan)
    bench_lap(.allocator_plan,&phase_clock)
    outputs:=make([]mem.Dynamic_Arena,memory_worker_ceiling())
    workers:[]Bench_Backing
    when MEMORY_BENCH {
        workers=make([]Bench_Backing,len(outputs))
        bench_storage.worker_outputs.allocator=runtime.heap_allocator()
        resize(&bench_storage.worker_outputs,len(outputs))
    }
    for &output,i in outputs {
        heap:=runtime.heap_allocator()
        when MEMORY_BENCH { heap=bench_backing(&workers[i]) }
        mem.dynamic_arena_init(&output,heap,heap)
    }
    defer for &output,i in outputs {
        when MEMORY_BENCH { bench_storage.worker_outputs[i]=bench_region(&workers[i]) }
        mem.dynamic_arena_destroy(&output)
        when MEMORY_BENCH { bench_release(&workers[i]) }
    }
    tasks:=make([]Memory_Search_Task,len(groups))
    for g,gi in groups { tasks[gi]={owner=gi,query=.Reach,seeds=g.seeds[:],advance=true} }
    found:=memory_run_searches(&inputs,tasks,outputs,s.first_state,progress)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    bench_lap(.allocator_search,&phase_clock)
    // Membership and caller validation depend only on Reach and Origins.
    // Batch all mandatory follow-ups, keeping their original group order.
    deferred:[dynamic]Memory_Search_Task
    strict:=make([]Cleanup_Reached,len(groups))
    // Empty maps compare equal to nil in Odin. An empty strict answer
    // must never fall back to the broader descriptor-inclusive result.
    ran_strict:=make([]bool,len(groups))
    for &g,gi in groups {
        if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
        g.origins=found[gi].origins
        s.limited=s.limited || g.origins.limited || found[gi].limited
        reach:=found[gi].reached
        strict_differs:=s.limited
        own_seeds:[dynamic]int
        for alloc,i in idx.allocations {
            if !cleanup_reached_at(reach,alloc.arena,0) { continue }
            if alloc.owns_allocator && to_release[alloc.value] { strict_differs=true }
            // A dispatcher can pass the heap to one implementation and temp
            // to another. Validate a context-dependent allocator origin against
            // the same target decision used for releases and returned values.
            domain:=memory_frames(&g.origins,alloc.arena)
            if len(idx.target_selection)>0 && !g.origins.limited && len(domain)>0 && !slice.contains(domain,0) {
                graphs:=#partial Memory_Trace_Graphs{.Allocator=&g.origins}
                frames:=#partial Memory_Trace_Frames{.Allocator=domain,.Owner=MEMORY_OPEN_FRAME[:]}
                if len(memory_trace_outcomes(&s,callers,alloc.site.entry,g.index,g.allocator.kind,false,graphs,frames,false,require_allocator=true,cache=&transitions))==0 {
                    g.excluded[i]=true; continue
                }
            }
            append(&g.allocator.allocations,i); append(&own_seeds,cleanup_fact(alloc.value,1))
            o.allocations[i].allocators+={g.allocator.kind}
        }
        for reset,i in idx.resets {
            if reset.default_temp_only && g.allocator.kind!=.Temp { continue }
            if cleanup_reached_at(reach,reset.arena,0) || g.allocator.interface!=nil && allocator_storage(idx,g.allocator.identity)==reset.arena { append(&g.allocator.resets,i) }
        }
        for store,i in idx.stores { if cleanup_reached(reach,store.value) { append(&g.allocator.stores,i) } }
        // A release frees the memory itself (layer 1), not elements inside it.
        for release,i in idx.releases {
            if release.guard==GUARD_FALSE { continue }
            if cleanup_reached_at(reach,release.value,1) { append(&g.allocator.releases,i) }
            if release.allocator!=0 && cleanup_reached_at(reach,release.allocator,0) { g.uses[i]=true }
        }
        waiting:=len(deferred)
        if strict_differs { append(&deferred,Memory_Search_Task{owner=gi,query=.Strict,seeds=g.seeds[:]}) }
        // Starting at each allocation outside any call finds the procedures
        // whose own result carries the memory out.
        if g.allocator.kind==.Context && g.allocator.interface==nil {
            append(&deferred,Memory_Search_Task{owner=gi,query=.Values,seeds=own_seeds[:]})
        }
        if len(deferred)>waiting { deferred[waiting].advance=true } else { memory_progress_advance(progress) }
    }
    bench_lap(.allocator_merge,&phase_clock)
    later:=memory_run_searches(&inputs,deferred[:],outputs,s.first_state,progress)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    first_limit:=len(groups)
    for task,i in deferred {
        if later[i].limited { first_limit=min(first_limit,task.owner); s.limited=true }
        switch task.query {
        case .Strict: strict[task.owner]=later[i].reached; ran_strict[task.owner]=true
        case .Values: context_values=later[i].reached
        case .Reach,.Store,.Backward,.Name:
        }
    }
    // A limited follow-up forces every subsequent group to use Strict.
    // Only groups that would otherwise reuse Reach need another search.
    clear(&deferred)
    for g,gi in groups {
        if ran_strict[gi] { continue }
        if gi>first_limit { append(&deferred,Memory_Search_Task{owner=gi,query=.Strict,seeds=g.seeds[:]}) }
        else { strict[gi]=found[gi].reached }
    }
    extra:=memory_run_searches(&inputs,deferred[:],outputs,s.first_state,progress)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    for task,i in deferred { strict[task.owner]=extra[i].reached }
    for &g,gi in groups {
        if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
        for release,ri in idx.releases { if cleanup_reached_at(strict[gi],release.value,1) { g.strict[ri]=true } }
    }

    memory_free_allocator_plan(&inputs.allocator_plan)
    bench_lap(.allocator_followup,&phase_clock)
    memory_progress_begin(progress,.Resolving_Releases)
    // Keep allocators that have something to show, in a stable order.
    for g in groups {
        a:=g.allocator
        if len(a.allocations)==0 && len(a.resets)==0 && !referenced[a.identity] && a.interface==nil { continue }
        a.caps=allocator_native_caps(idx,a.identity)
        if a.interface!=nil { a.caps=a.interface.caps }
        if a.kind==.Arena && a.has_site {
            entry:=&c.entries[a.site.entry]
            path,_:=relative_path(c.root,a.site.source.file,context.temp_allocator)
            name:=a.label
            if a.interface==nil { name=fmt.tprintf("%s · %s.%s",name,entry.package_name,entry.name) }
            a.qualified_label=fmt.aprintf("%s (%s:%d:%d)",name,path,a.site.source.line,a.site.source.column,allocator=out)
        }
        append(&o.allocators,a)
    }
    slice.sort_by(o.allocators[:],proc(a,b:Memory_Allocator)->bool {
        if a.kind!=b.kind { return a.kind<b.kind }
        if a.label!=b.label { return a.label<b.label }
        if a.site.source.offset!=b.site.source.offset { return a.site.source.offset<b.site.source.offset }
        if a.site.order!=b.site.order { return a.site.order<b.site.order }
        return a.identity<b.identity
    })
    for &g in groups {
        for a,i in o.allocators { if a.identity==g.allocator.identity && a.kind==g.allocator.kind && a.label==g.allocator.label && a.site==g.allocator.site { g.index=i; break } }
    }
    ids:=make(map[int]int)
    for a,i in o.allocators { ids[a.identity]=i }
    for &a in o.allocators {
        if a.interface==nil { continue }
        if i,ok:=ids[allocator_identity(idx,a.interface.backing)]; ok { a.backing_allocator=i }
        if i,ok:=ids[allocator_identity(idx,a.interface.internals)]; ok { a.internals_allocator=i }
    }
    // Keep the nearest caller that distinguishes this allocator. Following
    // context.allocator all the way back to main would obscure that call.
    // Candidate membership here is by allocator origin, not just the
    // allocation list. Preserve original group order and later exclusions.
    groups_by_arena:=make(map[int][dynamic]int)
    for &g,gi in groups {
        if g.index<0 { continue }
        for arena in g.origins.frames {
            _,list,_,_:=map_entry(&groups_by_arena,arena)
            append(list,gi)
        }
    }
    memberships:=make([]int,len(idx.allocations))
    for g in groups { for ai in g.allocator.allocations { memberships[ai]+=1 } }
    other_clock:=bench_now()
    for &g,gi in groups {
        facts:=make(map[int]int)
        for ai in g.allocator.allocations {
            if memberships[ai]>1 { id:=idx.allocations[ai].arena; facts[cleanup_fact(id,0)]=id }
        }
        if len(facts)==0 { continue }
        seeds:[dynamic]int
        for other in groups { if other.index!=g.index { append(&seeds,..other.seeds[:]) } }
        g.other_origins=memory_origins(&s,seeds[:],facts,allocator_inputs=to_site,profile=.Other,owner=gi)
    }
    bench_end(.other_origins,other_clock)
    o.release_routes=make([]Allocator_Release_Route,len(idx.releases),out)
    bt_release_effects:=bench_now()
    allocator_effects:=memory_release_effects(idx,groups[:],&o)
    bench_end(.release_effects,bt_release_effects)
    o.release_effects=slice.clone(allocator_effects,out)
    allocator_bookkeeping(idx,&o,out)
    effects:=make([]Memory_Release_Effect,len(allocator_effects)); copy(effects,allocator_effects)
    for release,i in idx.releases {
        if effects[i]==.Effective && release.guard!=GUARD_TRUE { effects[i]=.Possible }
    }
    released,possible:=memory_release_origins(&s,allocator_effects,allocation_facts,from_allocation)
    used_by:=make([]int,len(idx.releases))
    caller_used:=make([]bool,len(idx.releases))
    for g in groups {
        for ri in g.uses { used_by[ri]+=1; if g.allocator.kind==.Caller { caller_used[ri]=true } }
    }
    for &g in groups {
        if g.index<0 { continue }
        g.effects=make(map[int]Memory_Release_Effect)
        local:[]Memory_Release_Effect
        a:=&o.allocators[g.index]; a.free_mode=g.mode
        a.seeds=slice.clone(g.seeds[:],out); a.effects=make(map[int]Memory_Release_Effect,out)
        a.releases=make([dynamic]int,out)
        for ri in g.allocator.releases {
            release:=idx.releases[ri]; effect:=allocator_effects[ri]
            if g.mode==.Bulk_Only { effect=.Rejected }
            else if g.strict[ri] && !g.uses[ri] && used_by[ri]>0 && !caller_used[ri] && g.mode!=.Unspecified { effect=.Mismatch }
            else if g.mode==.Individual && effect==.Possible {
                same:=false
                if ai,ok:=allocation_facts[cleanup_fact(release.value,1)]; ok { same=idx.allocations[ai].arena==release.allocator }
                if !g.strict[ri] || g.uses[ri] && (used_by[ri]==1 || same) { effect=.Effective }
            }
            if o.release_routes[ri]!=.Normal { effect=allocator_effects[ri] }
            if g.mode!=.Bulk_Only && effect!=allocator_effects[ri] {
                if local==nil { local=slice.clone(allocator_effects) }
                local[ri]=effect
            }
            a.effects[ri]=effect
            if effect==.Effective && release.guard!=GUARD_TRUE { effect=.Possible }
            g.effects[ri]=effect
            if effect==.Effective && release.evidence!=0 { append(&a.releases,ri) }
        }
        g.released,g.possible=released,possible
        if local!=nil { g.released,g.possible=memory_release_origins(&s,local,allocation_facts,from_allocation) }
    }

    bench_lap(.release_resolution,&phase_clock)
    // Allocation fates. One backward search per question covers every site:
    // which values reach a release (as the memory itself), a store into a
    // field or global, or code outside the project's view.
    stored_seeds,escape_seeds:[dynamic]int
    retired:map[int]Cleanup_Predicate
    for item in idx.container_removals {
        previous,exists:=retired[item.value]
        retired[item.value]=cleanup_or(&idx.conditions,previous,item.site.guard) if exists else item.site.guard
    }
    former_seeds:[dynamic]int
    for store in idx.stores {
        guard,removed:=retired[store.value]
        if removed && cleanup_and(&idx.conditions,store.site.guard,-guard)==GUARD_FALSE {
            memory_value_seeds(&former_seeds,store.value)
        } else { memory_value_seeds(&stored_seeds,store.value) }
    }
    for use,i in idx.reads {
        if use.unknown || i in idx.boundary_handoffs { memory_value_seeds(&escape_seeds,use.value); memory_value_seeds(&escape_seeds,use.contents) }
    }
    for result in idx.results {
        // A result nobody in the project receives leaves the project.
        links:=cleanup_edges(idx.forward,result); returned:=false
        for arc in links.arcs { edge:=cleanup_bound(links,arc); if edge.call<0 { returned=true; break } }
        if !returned { memory_value_seeds(&escape_seeds,result) }
    }
    discarded_seeds:[dynamic]int
    for value in idx.discarded_results { memory_value_seeds(&discarded_seeds,value) }
    // Conditions and all seeds are frozen before dispatch. Each question
    // keeps its own work limit, parent paths and completeness flag.
    questions:=[3]Memory_Search_Task{
        {query=.Backward,seeds=stored_seeds[:]},
        {query=.Backward,seeds=escape_seeds[:]},
        {query=.Backward,seeds=discarded_seeds[:]},
    }
    backward:=Memory_Search_Inputs{index=idx,store_facts=allocation_facts,store_roles=from_allocation}
    answers:=memory_run_searches(&backward,questions[:],outputs,s.first_state,nil)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    for answer in answers { s.limited=s.limited || answer.limited }
    stored,escapes,discarded:=answers[0].origins,answers[1].origins,answers[2].origins
    // Only reconsider escapes that require an ambiguous receiver. A real
    // handoff, a persistent store or a proven release takes precedence.
    field_drops:map[int]int
    if !s.limited && !memory_index_incomplete(idx) && len(idx.uncertain_receiver)>0 && len(discarded.frames)>0 {
        for i in discarded.frames {
            if len(stored.frames[i])!=0 || len(released.frames[i])!=0 ||
               !slice.contains(escapes.frames[i][:],0) || !slice.contains(discarded.frames[i][:],0) { continue }
            if call:=memory_discarded_field(idx,idx.allocations[i]); call!=0 { field_drops[i]=call }
        }
        if len(field_drops)>0 {
            direct:=memory_origins(&s,escape_seeds[:],allocation_facts,from_allocation,definite_receivers=true)
            if direct.limited { clear(&field_drops) }
            else { for i in direct.frames { delete_key(&field_drops,i) } }
        }
    }
    o.limited=s.limited || memory_index_incomplete(idx)
    context_index:=-1
    for a,i in o.allocators { if a.kind==.Context && a.interface==nil { context_index=i } }
    work:mem.Dynamic_Arena
    mem.dynamic_arena_init(&work,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&work)
    drops:=loop_drop_sites(idx)
    handoffs:=boundary_outcome_sites(idx)
    bench_lap(.store_escape_origins,&phase_clock)
    name_rows:=Cleanup_Transfers{index=idx,family=.Names}
    defer cleanup_transfer_destroy(&name_rows)
    pending_names:=make([dynamic]Memory_Name_Request)
    memory_progress_begin(progress,.Allocations,len(idx.allocations))
    for alloc,i in idx.allocations {
        memory:=&o.allocations[i]; memory.outcomes.allocator=out
        if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
        defer memory_progress_advance(progress)
        {
            mem.dynamic_arena_reset(&work); context.allocator=mem.dynamic_arena_allocator(&work)
            graphs:=#partial Memory_Trace_Graphs{.Release=&released,.Possible=&possible,.Store=&stored,.Escape=&escapes,.Discard=&discarded}
            frames:=#partial Memory_Trace_Frames{.Owner=MEMORY_OPEN_FRAME[:],.Release=memory_frames(&released,i),.Possible=memory_frames(&possible,i),
                                         .Store=memory_frames(&stored,i),.Escape=memory_frames(&escapes,i),.Discard=memory_frames(&discarded,i)}
            relevant_groups:=groups_by_arena[alloc.arena]
            bench_add(.trace_groups,len(relevant_groups))
            for gi in relevant_groups {
                g:=&groups[gi]
                if g.excluded[i] { continue }
                graphs[.Allocator]=&g.origins; frames[.Allocator]=memory_frames(&g.origins,alloc.arena)
                graphs[.Release]=&g.released; frames[.Release]=memory_frames(&g.released,i)
                graphs[.Possible]=&g.possible; frames[.Possible]=memory_frames(&g.possible,i)
                graphs[.Other_Allocator]=&g.other_origins; frames[.Other_Allocator]=memory_frames(&g.other_origins,alloc.arena)
                mixed_allocator:=memberships[i]>1
                outcomes:=memory_trace_outcomes(&s,callers,alloc.site.entry,g.index,g.allocator.kind,g.mode!=.Bulk_Only,graphs,frames,mixed_allocator,out,cache=&transitions)
                if len(outcomes)==0 { append(&memory.outcomes,Memory_Outcome{allocator=g.index,fate=.Unresolved}) }
                append(&memory.outcomes,..outcomes)
            }
            if memory.allocators=={} {
                frames[.Allocator]=[]int{0}
                outcomes:=memory_trace_outcomes(&s,callers,alloc.site.entry,-1,.Context,true,graphs,frames,false,out,cache=&transitions)
                if len(outcomes)==0 { append(&memory.outcomes,Memory_Outcome{allocator= -1,fate=.Unresolved}) }
                for &x in outcomes { if x.fate==.Unreleased { x.fate=.Unresolved } }
                append(&memory.outcomes,..outcomes)
            }
        }
        if replacement:=drops[i]; replacement!=0 {
            count:=len(memory.outcomes)
            for j in 0..<count {
                x:=memory.outcomes[j]
                if x.call!=0 || x.allocator<0 || o.allocators[x.allocator].kind not_in (bit_set[Memory_Allocator_Kind]{.Context,.External}) { continue }
                if x.fate==.Unreleased { memory.outcomes[j].replacement=replacement }
                else if x.fate==.Possibly_Released || x.fate==.Released && idx.iterations[idx.paths[alloc.site.path].iteration].summary {
                    x.fate=.Unreleased; x.replacement=replacement; append(&memory.outcomes,x)
                }
            }
        }
        boundary_split_outcomes(idx,alloc,memory,handoffs[alloc.value])
        if call:=field_drops[i]; call!=0 && len(memory.outcomes)==1 {
            x:=memory.outcomes[0]
            if !x.limited && x.call==0 && x.boundary==0 && (x.fate==.Possibly_Released || x.fate==.Handed_Off) &&
               x.allocator>=0 && o.allocators[x.allocator].kind in (bit_set[Memory_Allocator_Kind]{.Context,.External}) {
                append(&memory.outcomes,Memory_Outcome{allocator=x.allocator,call=call,fate=.Unreleased,result="_"})
            }
        }
        slice.sort_by(memory.outcomes[:],proc(a,b:Memory_Outcome)->bool {
            if a.allocator!=b.allocator { return a.allocator<b.allocator }
            if a.fate!=b.fate { return a.fate<b.fate }
            if a.call!=b.call { return a.call<b.call }
            return a.boundary<b.boundary
        })
        memory.fate=.Unresolved
        for outcome,j in memory.outcomes {
            if j==0 { memory.fate=outcome.fate }
            else if memory.fate!=outcome.fate { memory.fate=.Mixed; break }
        }
        if memory.fate==.Mixed {
            context.allocator=mem.dynamic_arena_allocator(&work)
            memory_name_results(&s,alloc,memory.outcomes[:],i,&pending_names,&name_rows)
        }
    }
    cleanup_transfer_destroy(&name_rows)
    memory_name_retries(&s,&o,pending_names[:],&work)
    // Keep the original allocation and outcome order. Warning labels use
    // the selected return slot, so emit them only after all names are known.
    for alloc,i in idx.allocations {
        if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
        memory:=&o.allocations[i]
        reported_origin:=false
        for outcome,oi in memory.outcomes {
            if outcome.fate!=.Unreleased || outcome.allocator<0 || o.allocators[outcome.allocator].kind not_in (bit_set[Memory_Allocator_Kind]{.Context,.External}) { continue }
            site:=alloc.site
            if memory.fate==.Mixed || outcome.result=="_" { site=memory_outcome_site(idx,i,outcome) }
            else if reported_origin { continue }
            else { reported_origin=true }
            conditional:=memory_local_field_drop(outcome)
            for other in memory.outcomes {
                if other.call==outcome.call && other.fate!=outcome.fate { conditional=true; break }
            }
            append(&o.warnings,Memory_Warning{kind=.Unreleased,site=site,related=alloc.site,has_related=site.source!=alloc.site.source,
                possible=conditional || loop_optional_site(idx,site),owner=-1,allocator=outcome.allocator,allocation=i,outcome=oi})
        }
    }

    bench_lap(.outcomes,&phase_clock)
    memory_progress_begin(progress,.Hazards)
    // Owners: persistent fields and globals that hold allocated memory.
    by_slot:=make(map[int]int)
    seen_store:=make([]bool,len(idx.stores))
    for a,ai in o.allocators {
        for si in a.stores {
            store:=idx.stores[si]
            slot:=cleanup_inventory_slot(idx,store.slot)
            oi,exists:=by_slot[slot]
            if !exists {
                label:=store.site.label
                if key,named:=names[slot]; named && !strings.has_prefix(key,"#") { label=memory_slot_label(key) }
                append(&o.owners,Memory_Owner{slot=slot,label=label,stores=make([dynamic]int,out),releases=make([dynamic]int,out),possible_releases=make([dynamic]int,out),unreleased_stores=make([dynamic]int,out),allocators=make([dynamic]int,out)})
                oi=len(o.owners)-1; by_slot[slot]=oi
            }
            owner:=&o.owners[oi]
            if !seen_store[si] { append(&owner.stores,si); seen_store[si]=true }
            if len(owner.allocators)==0 || owner.allocators[len(owner.allocators)-1]!=ai { append(&owner.allocators,ai) }
        }
    }
    // Owners still show historical stores and their cleanup even after the
    // entry was removed. Allocation fates above use only surviving stores.
    if len(former_seeds)>0 {
        append(&stored_seeds,..former_seeds[:])
        stored=memory_origins(&s,stored_seeds[:],allocation_facts,from_allocation)
    }
    bench_lap(.owner_setup,&phase_clock)
    memory_owner_releases(&s,&o,&stored,effects,groups[:],callers,&inputs,outputs)
    bench_lap(.owner_releases,&phase_clock)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    o.limited=o.limited || s.limited
    for &owner in o.owners { memory_owner_status(&o,&owner) }
    slice.sort_by(o.owners[:],proc(a,b:Memory_Owner)->bool {
        if a.status!=b.status { return a.status<b.status }
        return a.label<b.label
    })
    for owner,oi in o.owners {
        if owner.status==.Temp_Escape {
            for si in owner.stores {
                for ai in owner.allocators {
                    a:=&o.allocators[ai]; if a.kind!=.Temp { continue }
                    if slice.contains(a.stores[:],si) { append(&o.warnings,Memory_Warning{kind=.Temp_Escape,site=idx.stores[si].site,owner=oi,allocator=ai,allocation=-1,reset_subject={.Store,si}}); break }
                }
            }
        }
        if len(owner.unreleased_stores)>0 { append(&o.warnings,Memory_Warning{kind=.No_Release,site=idx.stores[owner.unreleased_stores[0]].site,owner=oi,allocator=-1,allocation=-1}) }
    }

    // Within one procedure, a release followed by a use or a second release
    // of the same value. Values are bindings: reassigning the variable gives
    // it a new value, so `free(p); p = nil` is not followed by a use of p.
    reads_in:=make(map[int][dynamic]int); releases_in:=make(map[int][dynamic]int)
    // Predicate interning and its budget are shared across entries. Keep
    // first-release order, including when two entries have identical guards.
    release_entries:[dynamic]int
    for release,i in idx.releases {
        if allocator_effects[i]!=.Effective { continue }
        if release.site.entry not_in releases_in { append(&release_entries,release.site.entry) }
        list:=releases_in[release.site.entry]; append(&list,i); releases_in[release.site.entry]=list
    }
    for &use,i in idx.reads {
        if use.site.entry not_in releases_in || use.kind==.Descriptor || idx.pointer_transfers[i] { continue }
        _,list,_,_:=map_entry(&reads_in,use.site.entry)
        append(list,i)
    }
    Hazard_Key :: struct { location:Memory_Loop_Key, kind:Memory_Warning_Kind }
    reported:=make(map[Hazard_Key]int)
    backing_matches:=make(map[[2]int]Cleanup_Predicate)
    report :: proc(idx:^Cleanup_Index,o:^Memory_Overview,reported:^map[Hazard_Key]int,w:Memory_Warning) {
        key:=Hazard_Key{memory_loop_site(idx,w.site),w.kind}
        if at,exists:=reported^[key]; exists {
            if o.warnings[at].possible && !w.possible { o.warnings[at]=w }
        } else {
            reported^[key]=len(o.warnings); append(&o.warnings,w)
        }
    }
    for entry in release_entries {
        list:=releases_in[entry]
        if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
        uses:=reads_in[entry]
        // Only simple values can be filtered by origin. Carry loop and
        // backing alternatives through the original guarded target checks.
        simple:map[int][dynamic]int
        special,merged:[dynamic]int
        indexed:=len(list)>1 && len(uses)>64
        if indexed {
            for ui in uses {
                use:=&idx.reads[ui]
                v:=use.value
                if v in idx.loop_choices || v in idx.loop_headers || use.kind==.Backing && v in idx.backing_choices {
                    append(&special,ui)
                } else {
                    if origin,ok:=idx.field_origin[v]; ok { v=origin }
                    _,row,_,_:=map_entry(&simple,v)
                    append(row,ui)
                }
            }
        }
        for ri in list {
            release:=idx.releases[ri]
            if release.value==0 { continue }
            candidates:=uses[:]
            if indexed && release.value not_in idx.loop_choices && release.value not_in idx.backing_choices {
                v:=release.value
                if origin,ok:=idx.field_origin[v]; ok { v=origin }
                same:=simple[v]
                clear(&merged)
                j:=0
                for ui in same {
                    for j<len(special) && special[j]<ui { append(&merged,special[j]); j+=1 }
                    append(&merged,ui)
                }
                append(&merged,..special[j:])
                candidates=merged[:]
            }
            bench_add(.local_use_pairs,len(candidates)); bench_add(.local_release_pairs,len(list))
            local_clock:=bench_now()
            for ui in candidates {
                use:=idx.reads[ui]
                guard:=memory_target_guard(idx,release,use.value,use.site.label,use.kind==.Backing,&backing_matches)
                prior:=false
                if guard==GUARD_FALSE || !memory_runs_after(idx,release.site,use.site) {
                    prior=loop_prior_release(idx,release,use.site,use.value)
                    if !prior { continue }
                    guard=release.guard
                }
                active:=cleanup_and(&idx.conditions,use.site.guard,guard)
                if active==GUARD_FALSE { continue }
                possible:=prior || loop_optional_site(idx,use.site) || cleanup_and(&idx.conditions,use.site.guard,-guard)!=GUARD_FALSE
                report(idx,&o,&reported,Memory_Warning{kind=.Use_After_Free,prior_iteration=prior,possible=possible,backing_access=use.kind==.Backing,site=use.site,related=release.site,has_related=true,owner=-1,allocator=-1,allocation=-1,earlier_release=ri,condition=active})
            }
            bench_lap(.local_reads,&local_clock)
            for rj in list {
                other:=idx.releases[rj]
                guard:=memory_target_guard(idx,release,other.value,other.site.label,true,&backing_matches)
                prior:=false
                if guard==GUARD_FALSE || !memory_runs_after(idx,release.site,other.site) {
                    prior=loop_prior_release(idx,release,other.site,other.value)
                    if !prior { continue }
                    guard=release.guard
                }
                active:=cleanup_and(&idx.conditions,guard,other.guard)
                if active==GUARD_FALSE { continue }
                possible:=prior || loop_optional_site(idx,other.site) || cleanup_and(&idx.conditions,other.site.guard,-guard)!=GUARD_FALSE || cleanup_and(&idx.conditions,other.site.guard,-other.guard)!=GUARD_FALSE
                report(idx,&o,&reported,Memory_Warning{kind=.Double_Free,prior_iteration=prior,possible=possible,site=other.site,related=release.site,has_related=true,owner=-1,allocator=-1,allocation=-1,earlier_release=ri,second_release=rj,condition=active})
            }
            bench_end(.local_duplicates,local_clock)
        }
    }


    bench_lap(.local_hazards,&phase_clock)
    memory_order_hazards(idx,&o,out,order_budget,from_allocation,callers)
    if cleanup_stopping(idx) { o.interrupted=true; o.limited=true; return o }
    bench_lap(.order,&phase_clock)
    memory_async_lifetimes(idx,&o,out,callers)
    bench_lap(.async_lifetime,&phase_clock)
    memory_borrow_lifetimes(idx,&o,out)

    bench_lap(.borrows,&phase_clock)
    memory_progress_begin(progress,.Summarizing)
    // Procedure summaries and the procedures that return context memory.
    returns:=make(map[int]bool)
    for result,entry in idx.results {
        layers:=CLEANUP_VALUE_LAYERS-1 if idx.record_results[result] else 1
        for layer in 1..=layers {
            if .Unmatched in context_values[cleanup_fact(result,layer)] { returns[entry]=true; break }
        }
    }
    append(&o.warnings, ..idx.boundary_warnings[:])
    by_entry:=make(map[int]int)
    procedure :: proc(o:^Memory_Overview,by_entry:^map[int]int,entry:int,out:mem.Allocator) -> ^Memory_Procedure {
        if i,ok:=by_entry^[entry]; ok { return &o.procedures[i] }
        append(&o.procedures,Memory_Procedure{entry=entry,allocations=make([dynamic]int,out),releases=make([dynamic]int,out),possible_releases=make([dynamic]int,out),frees=make([dynamic]string,out),call_results=make([dynamic]Memory_Call_Result,out)})
        by_entry^[entry]=len(o.procedures)-1; return &o.procedures[len(o.procedures)-1]
    }
    partial_async:map[int]bool
    for row,i in o.async_lifetimes {
        if row.limited { partial_async[row.call]=true }
        entries:=[dynamic]int{}
        for step in row.steps { memory_append_unique(&entries,step.site.entry) }
        for entry in entries {
            p:=procedure(&o,&by_entry,entry,out); p.async_rows.allocator=out; append(&p.async_rows,i)
        }
    }
    o.async_limited=len(partial_async)
    bt_allocator_lifetimes:=bench_now()
    memory_collect_allocator_lifetimes(idx,&o,prepared,out)
    bench_end(.allocator_lifetimes,bt_allocator_lifetimes)
    row_clock:=bench_now()
    for alloc,i in idx.allocations {
        p:=procedure(&o,&by_entry,alloc.site.entry,out); append(&p.allocations,i)
        if .Temp in o.allocations[i].allocators { p.uses_temp=true }
        if o.allocations[i].fate!=.Mixed { continue }
        for outcome,j in o.allocations[i].outcomes {
            if outcome.call==0 { continue }
            receiver:=procedure(&o,&by_entry,idx.call_sites[outcome.call].entry,out)
            append(&receiver.call_results,Memory_Call_Result{i,outcome,j})
            if outcome.fate==.Temp { receiver.uses_temp=true }
        }
    }
    for release,i in idx.releases {
        if effects[i]!=.Effective && effects[i]!=.Possible { continue }
        p:=procedure(&o,&by_entry,release.site.entry,out)
        if effects[i]==.Possible { append(&p.possible_releases,i); continue }
        append(&p.releases,i)
        if param,ok:=idx.release_params[release.value]; ok && param[0]==p.entry {
            name:=c.entries[p.entry].params[param[1]].name
            if !slice.contains(p.frees[:],name) { append(&p.frees,name) }
        }
    }
    for record,i in idx.indirect {
        p:=procedure(&o,&by_entry,idx.call_sites[record.call].entry,out)
        p.indirect.allocator=out; append(&p.indirect,i)
    }
    for boundary,i in idx.boundaries {
        p:=procedure(&o,&by_entry,boundary.site.entry,out); p.boundaries.allocator=out; append(&p.boundaries,i)
    }
    for entry in returns { p:=procedure(&o,&by_entry,entry,out); p.returns_memory=true }
    for &p in o.procedures { p.takes_allocator=allocator_procedures[p.entry] }
    slice.sort_by(o.procedures[:],proc(a,b:Memory_Procedure)->bool { return a.entry<b.entry })
    if context_index>=0 {
        for entry in returns {
            e:=&c.entries[entry]
            if allocator_procedures[entry] { continue }
            site:=Cleanup_Site{entry=entry,source=e.source,text=e.signature,label=e.name}
            append(&o.warnings,Memory_Warning{kind=.Context_Result,site=site,owner=-1,allocator=context_index,allocation=-1})
        }
    }
    bench_lap(.summary_rows,&row_clock)
    slice.sort_by(o.warnings[:],proc(a,b:Memory_Warning)->bool {
        if a.kind!=b.kind { return a.kind<b.kind }
        if a.site.source.file!=b.site.source.file { return a.site.source.file<b.site.source.file }
        if a.site.source.offset!=b.site.source.offset { return a.site.source.offset<b.site.source.offset }
        if a.site.order!=b.site.order { return a.site.order<b.site.order }
        if a.ordered_call!=b.ordered_call { return a.ordered_call<b.ordered_call }
        return a.allocation<b.allocation
    })
    bench_lap(.warning_sort,&row_clock)
    sources:=make(map[Source_Location]bool)
    for &a in o.allocators {
        clear(&sources); for i in a.allocations { sources[idx.allocations[i].site.source]=true }; a.site_count=len(sources)
    }
    for &p in o.procedures {
        clear(&sources); for i in p.allocations { sources[idx.allocations[i].site.source]=true }; p.site_count=len(sources)
    }
    clear(&sources)
    for key,loop in idx.loops { if loop.summarized || idx.widened_loops[key] { sources[key.source]=true } }
    o.summarized_loops=len(sources)
    o.interrupted=cleanup_stopping(idx)
    o.limited=o.limited || idx.conditions.limited || o.interrupted
    memory_count_partial_rows(idx,&o)
    bench_end(.summary_counts,row_clock)
    bench_end(.summaries,phase_clock)
    return o
}

memory_owner_status :: proc(o:^Memory_Overview,owner:^Memory_Owner) {
    temp_memory,context_memory,caller_memory:=false,false,false
    for ai in owner.allocators {
        #partial switch o.allocators[ai].kind {
        case .Temp: temp_memory=true
        case .Context,.External: context_memory=true
        case .Caller: caller_memory=true
        }
    }
    owner.has_context=context_memory
    owner.status=memory_stored_release_status(context_memory,len(owner.unreleased_stores)>0,len(owner.releases)>0,len(owner.possible_releases)>0)
    if owner.status==.Arena && caller_memory { owner.status=.Caller }
    if temp_memory { owner.status=.Temp_Escape }
}
