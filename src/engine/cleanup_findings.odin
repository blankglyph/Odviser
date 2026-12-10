package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:sync"

Cleanup_Kind :: enum { Allocation, Prior_Allocation, At_Reset, Caller_Binding, External_Store, Prior_Store, Later_Read, Caller_Read, Unknown_Call, Caller_Unknown_Call }
Cleanup_Finding :: struct { kind:Cleanup_Kind, site:Cleanup_Site, allocation:int }
Cleanup_Findings :: struct { items:[dynamic]Cleanup_Finding, limited:bool, match:Cleanup_Reset_Match }
Cleanup_Reset_Match :: enum { None, Possible, Confirmed }
// An overview query follows only origins of the selected value. A store also
// has to receive that instance through a call within the reset's lifetime.
Cleanup_Observation :: struct {
    origins:map[int]bool, site:Cleanup_Site, value,slot:int, store:bool,
}
// Layer 0 carries an allocator, layer 1 the allocation itself. Each container
// adds a role: an ordinary element (including a map value) or a map key.
// Keep the outer two roles at deeper nesting levels. Only layer 1 can be freed.
Cleanup_Hit :: enum { Reached, Unmatched } // Unmatched: reached outside any entered call
Cleanup_Reached :: map[int]bit_set[Cleanup_Hit]
Cleanup_Search :: struct { index:^Cleanup_Index, limited:bool, first_state:[]int, attempt:^Memory_Walk_Attempt }
Cleanup_Flow_Options :: struct {
    allocates:map[int][dynamic]int, // allocator value -> values it allocates (layer 0 -> 1)
    path:int,                       // layer-1 join edges must be compatible with this branch path
    reset:^Cleanup_Reset,           // a layer-0 call in the reset's procedure must precede it
    retired_calls:map[int]bool,     // allocator calls whose region has already ended
    definite_receivers:bool,         // exclude paths that depend on an unidentified field receiver
    backward:bool,                  // edges is idx.backward: containment edges are undone
    relevant:[]bool,                // optional graph slice containing every possible answer
    partitions:[]u64, partition:u64, // one bit of a solved reverse SCC summary
    covered:[]u16, // open facts already answered by a shared store search
    observations:[]bool,            // values the caller will inspect in the result
    roles:[]u8,                     // possible allocation roles per value, for backward queries
    origins:^Cleanup_Origin_Query,   // retain call paths reaching selected allocation facts
    window:^Cleanup_Call_Window,     // backward search for a callable in one reset's call tree
    site_entry:int,
    plan:Memory_Allocator_Plan, mask:u32, // only path-independent forward allocator searches
}
Cleanup_Call_Window :: struct { root:int, edges:map[[2]int]bool } // {call site, target procedure}
Cleanup_Caller :: struct { entry,call:int }   // a caller's entry and the call that entered the callee
Cleanup_Return :: struct { call,target:int }  // a callee entry's exit, returned through call to target
Cleanup_Origins :: struct {
    frames:map[int][dynamic]int, // allocation index -> frames in which it was reached
    parents:map[int][]Cleanup_Caller,
    limited:bool,
}
Cleanup_Origin_Query :: struct {
    facts:map[int]int, allocator:mem.Allocator, result:Cleanup_Origins,
    visited:int,
    capture:[]u16, // optional destination for open facts in a completed search
    sample:^int, // candidate shared fact for repeated owner queries
    prepare_stores,store_frames:^Cleanup_Store_Summaries, // build once from all remaining seeds, then query individual stores
}
Cleanup_Flow_State :: struct {
    seen:Cleanup_State_Set, work:[dynamic][2]int, reached:Cleanup_Reached,
    trace_origins:bool,
    open,covered:[]u16,
    observations:[]bool,
    first_state:[]int,
    roles:[]u8,
    callers:map[int][dynamic]Cleanup_Caller, returns:map[int][dynamic]Cleanup_Return,
}
// A safety bound on path edges. The search is polynomial; the bound only
// guards pathological inputs, and the review reports when it is reached.
CLEANUP_FLOW_LIMIT :: 8_000_000
cleanup_compatible :: proc(idx:^Cleanup_Index,a,b:int) -> bool {
    for left:=a;left!=0;left=idx.paths[left].parent {
        for right:=b;right!=0;right=idx.paths[right].parent {
            if idx.paths[left].fork==idx.paths[right].fork && idx.paths[left].arm!=idx.paths[right].arm { return false }
        }
    }
    return true
}
cleanup_dominates :: proc(idx:^Cleanup_Index,parent,path:int) -> bool {
    for p:=path;p!=0;p=idx.paths[p].parent { if p==parent { return true } }; return parent==0
}
cleanup_before :: proc(idx:^Cleanup_Index,site,reset:Cleanup_Site) -> bool {
    return site.entry!=reset.entry || site.order<reset.order && cleanup_compatible(idx,site.path,reset.path)
}
CLEANUP_VALUE_LAYERS :: 8
// Allocator references can also be stored as keys or elements. Reserve
// a second copy of the containment roles for those references.
CLEANUP_LAYERS :: 2*CLEANUP_VALUE_LAYERS
cleanup_fact :: proc(value,layer:int) -> int { return value*CLEANUP_LAYERS+layer }
cleanup_fact_value :: proc(fact:int) -> int { return fact/CLEANUP_LAYERS }
// Reached as memory in any value layer: the memory itself or an element.
cleanup_reached :: proc(r:Cleanup_Reached,value:int) -> bool {
    for layer in 1..<CLEANUP_VALUE_LAYERS { if cleanup_reached_at(r,value,layer) { return true } }
    return false
}
cleanup_reached_at :: proc(r:Cleanup_Reached,value,layer:int) -> bool { return .Reached in r[cleanup_fact(value,layer)] }
// The layers a fact moves to across an intraprocedural edge. Following an
// edge backward undoes it, so backward Contains extracts and Extract contains.
cleanup_layers_after :: proc(kind:Cleanup_Edge_Kind,layer:int,backward:bool) -> (out:[3]int,count:int) {
    if kind==.Backing || kind==.Contents {
        if (kind==.Backing)==(layer<=1) { return {layer,0,0},1 }
        return {},0
    }
    if kind==.Flow { return {layer,0,0},1 }
    allocator:=layer==0 || layer>=CLEANUP_VALUE_LAYERS
    role:=1 if layer==0 else layer%CLEANUP_VALUE_LAYERS
    out,count=cleanup_roles_after(kind,role,backward)
    if allocator {
        for i in 0..<count { out[i]=0 if out[i]==1 else CLEANUP_VALUE_LAYERS+out[i] }
    }
    return
}
cleanup_roles_after :: proc(kind:Cleanup_Edge_Kind,layer:int,backward:bool) -> (out:[3]int,count:int) {
    key:=int(kind==.Contains_Key || kind==.Extract_Key)
    deeper:=kind==.Contains || kind==.Contains_Key || kind==.Record_Member
    if backward { deeper=!deeper }
    // The low bit names the outermost role. Layers 2..3 have one role,
    // 4..7 have two known roles and possibly more underneath.
    if deeper {
        if layer==1 { return {2+key,0,0},1 }
        return {4+2*(layer%2)+key,0,0},1
    }
    if layer==1 || layer%2!=key { return {},0 }
    if layer<4 { return {1,0,0},1 }
    inner:=(layer/2)%2
    return {2+inner,4+inner,6+inner},3
}
cleanup_propagate :: proc(f:^Cleanup_Flow_State,entry,fact:int) {
    key:=[2]int{entry,fact}
    if f.roles!=nil && f.roles[cleanup_fact_value(fact)] & (u8(1)<<uint(fact%CLEANUP_LAYERS))==0 { return }
    if fact<CLEANUP_LAYERS { return }
    if f.covered!=nil && f.covered[cleanup_fact_value(fact)] & (1<<uint(fact%CLEANUP_LAYERS))!=0 { return }
    if f.open!=nil {
        bit:=u16(1)<<uint(fact%CLEANUP_LAYERS)
        value:=cleanup_fact_value(fact)
        if f.open[value]&bit!=0 { return }
        if entry==0 { f.open[value]|=bit }
    }
    // Most values are reached in just one (frame, role). Store that state
    // directly and hash only alternatives. A reused index is valid only
    // if it names this value in the current query's own work queue.
    // The open bitmap already tested and inserted this exact (0,fact).
    // A narrower invocation still needs its own visited-set entry.
    first:=entry==0 && f.open!=nil
    if !first && f.first_state!=nil {
        value:=cleanup_fact_value(fact)
        i:=f.first_state[value]-1
        first=i<0 || i>=len(f.work) || cleanup_fact_value(f.work[i][1])!=value
        if first { f.first_state[value]=len(f.work)+1 }
        else if f.work[i]==key { return }
    }
    if !first && !cleanup_state_insert(&f.seen,entry,fact) { return }
    append(&f.work,key)
    if f.trace_origins || f.observations!=nil && !f.observations[cleanup_fact_value(fact)] { return }
    hits:=f.reached[fact]; hits+={.Reached}
    if entry==0 { hits+={.Unmatched} }
    f.reached[fact]=hits
}
// In the reset's own procedure, an allocator may only enter calls made
// before the reset (and, for a temp region, after the region begins).
cleanup_call_allowed :: proc(idx:^Cleanup_Index,reset:^Cleanup_Reset,call:int) -> bool {
    if reset==nil { return true }
    site:=idx.call_sites[call]
    if site.entry!=reset.site.entry { return true }
    return cleanup_before(idx,site,reset.site) && (!reset.scoped || site.order>reset.since)
}

// Retain just the portion of the matched-call search leading to an allocation.
// Frame 0 is an open caller context. Other frames have a finite graph of
// possible callers, even for recursive procedures.
cleanup_collect_origins :: proc(f:^Cleanup_Flow_State,q:^Cleanup_Origin_Query) {
    out:=&q.result
    out.frames=make(map[int][dynamic]int,q.allocator)
    out.parents=make(map[int][]Cleanup_Caller,q.allocator)
    pending:[dynamic]int
    for state in f.work {
        frame,fact:=state[0],state[1]
        alloc,found:=q.facts[fact]; if !found { continue }
        frames:=out.frames[alloc]; frames.allocator=q.allocator
        append(&frames,frame); out.frames[alloc]=frames
        if frame!=0 { append(&pending,frame) }
    }
    cleanup_origin_parents(out,&pending,f.callers,q.allocator)
}

cleanup_origin_parents :: proc(out:^Cleanup_Origins,pending:^[dynamic]int,parents:map[int][dynamic]Cleanup_Caller,allocator:mem.Allocator) {
    for head:=0;head<len(pending^);head+=1 {
        frame:=pending^[head]
        if _,seen:=out.parents[frame]; seen { continue }
        callers:=parents[frame]
        out.parents[frame]=slice.clone(callers[:],allocator)
        for caller in callers { if caller.entry!=0 { append(pending,caller.entry) } }
    }
}
// Matched call and return reachability, after Reps, Horwitz and Sagiv. A
// path edge (entry, fact) means fact is reachable within one invocation that
// began at entry. Entry 0 is an unmatched context: a seed, or storage shared
// across procedures, from which a return may reach any caller. Each callee
// is explored once per entry fact and its exits are recorded as summaries
// that every caller reuses, so an allocation returned by helper(arenaA) never
// reaches a call to helper(arenaB), and the cost grows with procedures and
// entries rather than with the number of call paths.
//
// Positive edge calls enter a callee, negative ones return from it. In the
// backward edge map the signs are swapped, so the same search runs backward.
cleanup_flow :: proc(s:^Cleanup_Search,edges:Cleanup_Graph,seeds:[]int,options:=Cleanup_Flow_Options{},work_limit:=CLEANUP_FLOW_LIMIT,profile:=Bench_Allocation.None,owner:= -1) -> Cleanup_Reached {
    if options.plan.offsets!=nil {
        assert(options.path==0 && !options.backward && options.mask!=0)
        return cleanup_walk(s,edges,seeds,options,work_limit,profile,owner,true,false,false,nil)
    }
    if options.partitions!=nil {
        assert(options.partition!=0 && options.relevant==nil)
        return cleanup_walk(s,edges,seeds,options,work_limit,profile,owner,false,false,true,nil)
    }
    return cleanup_walk(s,edges,seeds,options,work_limit,profile,owner,false,false,false,nil)
}

cleanup_walk :: proc(s:^Cleanup_Search,edges:Cleanup_Graph,seeds:[]int,options:Cleanup_Flow_Options,work_limit:int,profile:Bench_Allocation,owner:int,$planned,$reuse,$partitioned:bool,transfer:^Transfer_Attempt) -> Cleanup_Reached {
    bench_begin:=bench_now(); defer bench_end(.flow_tasks,bench_begin)
    idx:=s.index
    when MEMORY_BENCH { bench_seeds(seeds,options,work_limit) }
    // Only the independent, path-free queries in memory_run_searches opt in.
    attempt:=s.attempt
    if attempt!=nil {
        assert(work_limit==CLEANUP_FLOW_LIMIT && options.path==0 && options.reset==nil && options.window==nil &&
               !options.definite_receivers && options.retired_calls==nil && transfer==nil)
        if restored,ok:=memory_walk_restore(attempt,idx,edges,seeds,options); ok { return restored }
    }
    reached:Cleanup_Reached
    if options.origins==nil { reached=make(Cleanup_Reached) }
    // The result outlives this search. Work queues and call/return pairs
    // can be reclaimed before the next allocator or field query starts.
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    if q:=options.origins; q!=nil && q.store_frames!=nil && work_limit==CLEANUP_FLOW_LIMIT {
        if cleanup_query_store_frames(q,idx,seeds) { bench_add(.summary_hits,1); return reached }
    }
    // The visited set and work queue are the largest structures of a search.
    // Keep them on the heap so growing them releases the previous buffers.
    f:=Cleanup_Flow_State{reached=reached,trace_origins=options.origins!=nil,roles=options.roles,first_state=s.first_state,observations=options.observations,
        work=make([dynamic][2]int,runtime.heap_allocator()),
        callers=make(map[int][dynamic]Cleanup_Caller),returns=make(map[int][dynamic]Cleanup_Return)}
    f.covered=options.covered
    if q:=options.origins; q!=nil { f.open=q.capture }
    cleanup_state_set_init(&f.seen,runtime.heap_allocator())
    defer { cleanup_state_set_destroy(&f.seen); delete(f.work) }
    // A negative frame traces a procedure parameter back through the callers
    // reached inside this guard. At the guard's own procedure the parameter
    // may have come from any caller, including before the guard was installed.
    initial:=0
    if options.window!=nil && options.site_entry!=options.window.root { initial= -1-options.site_entry }
    for seed in seeds {
        when partitioned {
            if options.partitions[cleanup_fact_value(seed)] & options.partition!=0 { cleanup_propagate(&f,initial,seed) }
        } else {
            if options.relevant==nil || options.relevant[cleanup_fact_value(seed)] { cleanup_propagate(&f,initial,seed) }
        }
    }
    edge_count,visited:=0,0
    comparisons:=0
    collect_ns:i64
    exhausted:=false
    when MEMORY_BENCH {
        defer {
            if profile!=.None {
                i:=sync.atomic_add(&bench_search_count,1)
                if i<len(bench_searches) {
                    frames:=0
                    if options.origins!=nil { frames=len(options.origins.result.frames) }
                    bench_searches[i]={profile,owner,len(seeds),visited,len(f.work),edge_count,comparisons,len(f.reached),frames,
                                       bench_now()-bench_begin,collect_ns,exhausted}
                }
            }
        }
    }
    when MEMORY_BENCH { defer { bench_local_flow_states+=visited } }
    defer { bench_add(.flow_states,visited); bench_add(.flow_edges,edge_count) }
    for head:=0;head<len(f.work);head+=1 {
        if head%1024==0 && cleanup_stopping(idx) {
            s.limited=true
            if options.origins!=nil { options.origins.result={limited=true} }
            return reached
        }
        when reuse {
            if transfer.count>0 && len(f.work)>transfer.bound-transfer.count {
                transfer.retry=true
                return reached
            }
        }
        // An open path can take every return that a specific invocation
        // can, and enters nested calls with an unrestricted parent. Skip
        // narrower copies of that same fact, including ones already queued.
        // Keep all frames when preparing a union for independent stores:
        // an open path for one store cannot subsume another store's path.
        if head==4096 && work_limit>4096 && len(f.first_state)>0 && f.open==nil && options.window==nil && (options.origins==nil || options.origins.prepare_stores==nil) {
            f.open=make([]u16,len(f.first_state))
            for state in f.work { if state[0]==0 { f.open[cleanup_fact_value(state[1])]|=1<<uint(state[1]%CLEANUP_LAYERS) } }
        }
        if head>=min(work_limit,CLEANUP_FLOW_LIMIT) { when MEMORY_BENCH { exhausted=true }; bench_add(.flow_limits,1); s.limited=true; break }
        when MEMORY_BENCH { visited+=1 }
        entry,fact:=f.work[head][0],f.work[head][1]
        value,layer:=fact/CLEANUP_LAYERS,fact%CLEANUP_LAYERS
        allocator:=layer==0 || layer>=CLEANUP_VALUE_LAYERS
        if entry!=0 && f.open!=nil && f.open[value] & (1<<uint(layer))!=0 { continue }
        if options.definite_receivers && idx.uncertain_receiver[value] { continue }
        // Fields and globals outlive the invocation that stored into them.
        if entry!=0 {
            shared:bool
            when planned { shared=options.plan.offsets[value]&ALLOCATOR_SHARED!=0 }
            else { shared=idx.shared[value] }
            if shared { cleanup_propagate(&f,0,fact); continue }
        }
        if layer==0 {
            allocated:=options.allocates[value]
            for target in allocated { cleanup_propagate(&f,entry,cleanup_fact(target,1)) }
        }
        links:Cleanup_Edges
        compact:[]Memory_Allocator_Arc
        degree:int
        when planned {
            offsets:=options.plan.offsets
            compact=options.plan.arcs[offsets[value]&~ALLOCATOR_SHARED:offsets[value+1]&~ALLOCATOR_SHARED]
            degree=len(compact)
        } else {
            links=cleanup_edges(edges,value)
            degree=len(links.arcs)
        }
        when MEMORY_BENCH { edge_count+=degree }
        for j in 0..<degree {
            edge:Cleanup_Edge
            when planned {
                arc:=compact[j]
                if arc.target & options.mask==0 { continue }
                edge={to=int(arc.target&ALLOCATOR_VALUE),kind=Cleanup_Edge_Kind((arc.target>>26)&7),call=int(arc.call)}
            } else {
                edge=cleanup_at(links,j)
                when partitioned {
                    if options.partitions[edge.to] & options.partition==0 { continue }
                } else {
                    if options.relevant!=nil && !options.relevant[edge.to] { continue }
                }
            }
            if edge.call!=0 && options.roles!=nil && options.roles[edge.to] & (u8(1)<<uint(layer))==0 { continue }
            target:=cleanup_fact(edge.to,layer)
            if edge.call==0 {
                if !allocator && options.path!=0 && edge.path!=0 && !cleanup_compatible(idx,edge.path,options.path) { continue }
                layers,count:=cleanup_layers_after(edge.kind,layer,options.backward)
                for k in 0..<count { cleanup_propagate(&f,entry,cleanup_fact(edge.to,layers[k])) }
            } else if edge.call>0 {
                if allocator && (options.retired_calls[edge.call] || !cleanup_call_allowed(idx,options.reset,edge.call)) { continue }
                _,waiting,_,_:=map_entry(&f.callers,target); append(waiting,Cleanup_Caller{entry,edge.call})
                when reuse {
                    if len(f.work)<=transfer.bound && len(transfer.batch.rows)>0 {
                        if row,known:=transfer.batch.rows[target]; known {
                            cleanup_transfer_apply(transfer,&f,target)
                            if transfer.retry { return reached }
                            for exit in row.exits[edge.call] { cleanup_propagate(&f,entry,exit) }
                            continue
                        }
                    }
                }
                cleanup_propagate(&f,target,target)
                // Reuse exits the callee already reached from this entry.
                if done,ok:=f.returns[target]; ok {
                    when MEMORY_BENCH { comparisons+=len(done) }
                    for r in done { if r.call==edge.call { cleanup_propagate(&f,entry,r.target) } }
                }
            } else if entry==0 {
                cleanup_propagate(&f,0,target)
            } else if entry<0 {
                call:= -edge.call
                if options.window.edges[{call,-1-entry}] {
                    caller:=idx.call_sites[call].entry
                    frame:=0 if caller==options.window.root else -1-caller
                    cleanup_propagate(&f,frame,target)
                }
            } else {
                call:= -edge.call
                _,done,_,_:=map_entry(&f.returns,entry); append(done,Cleanup_Return{call,target})
                if waiting,ok:=f.callers[entry]; ok {
                    when MEMORY_BENCH { comparisons+=len(waiting) }
                    for c in waiting { if c.call==call { cleanup_propagate(&f,c.entry,target) } }
                }
            }
        }
    }
    when reuse {
        if !s.limited {
            cleanup_transfer_finish(transfer,&f,edges)
            if transfer.retry { return reached }
        }
    }
    if options.origins!=nil && options.origins.prepare_stores!=nil {
        if !s.limited {
            cleanup_prepare_store_summaries(options.origins.prepare_stores,&f,idx,options.origins,seeds)
        }
    } else if options.origins!=nil {
        options.origins.visited=len(f.work)
        if sample:=options.origins.sample; sample!=nil && f.open!=nil && len(f.work)>=CLEANUP_STORE_TRIGGER_WORK {
            sample^=cleanup_shared_store_seed(idx,f.open)
        }
        start:=bench_now()
        cleanup_collect_origins(&f,options.origins)
        when MEMORY_BENCH { collect_ns=bench_now()-start }
    }
    if attempt!=nil && !s.limited { memory_walk_capture(attempt,idx,edges,seeds,options,&f) }
    return f.reached
}
// Intersect the allocation's lifetime with preceding resets in this invocation.
// A mark protects older allocations. A conditional end leaves the complementary
// path live for a later reset.
cleanup_live_until :: proc(idx:^Cleanup_Index,allocation:Cleanup_Allocation,until:Cleanup_Site,native_only:bool) -> Cleanup_Predicate {
    arena,site:=allocation.arena,allocation.site
    c:=&idx.conditions
    live:=cleanup_and(c,site.guard,until.guard)
    retirements:=idx.retirements[site.entry]
    for earlier in retirements {
        if earlier.arena!=allocator_storage(idx,arena) || earlier.site.order>=until.order ||
           !cleanup_before(idx,site,earlier.site) || !cleanup_compatible(idx,earlier.site.path,until.path) ||
           earlier.scoped && site.order<=earlier.since { continue }
        active:=earlier.site.guard
        if earlier.default_temp_only && !native_only { active=cleanup_and(c,active,GUARD_UNKNOWN) }
        live=cleanup_and(c,live,-active)
        if live==GUARD_FALSE { break }
    }
    // A reset cannot retire a value already returned to the same allocator
    // by a supported individual free. Order-dependent frees remain possible.
    if mode,known:=idx.individual_free[arena]; allocation.value!=0 && live!=GUARD_FALSE && known && mode!=.Bulk_Only {
        for release in idx.releases {
            if release.site.entry!=site.entry || release.value!=allocation.value && release.evidence!=allocation.value ||
               release.site.order>=until.order || !cleanup_before(idx,site,release.site) ||
               !cleanup_compatible(idx,release.site.path,until.path) { continue }
            active:=release.guard
            if mode==.Order_Dependent || mode==.Unspecified || !allocation.owns_allocator && release.allocator!=arena { active=cleanup_and(c,active,GUARD_UNKNOWN) }
            live=cleanup_and(c,live,-active)
        }
    }
    return live
}
cleanup_live_on_return :: proc(idx:^Cleanup_Index,alloc:Cleanup_Allocation,native_only:bool) -> bool {
    exit:=Cleanup_Site{entry=alloc.site.entry,order=max(int),guard=GUARD_TRUE}
    return cleanup_live_until(idx,alloc,exit,native_only)!=GUARD_FALSE
}
// A different procedure can reset thread-local memory that dies before its
// allocating procedure returns only through a call made during that lifetime.
cleanup_calls_to :: proc(idx:^Cleanup_Index,target:int) -> map[int]bool {
    parents:=make(map[int][dynamic]int)
    for _,calls in idx.entry_calls {
        for call in calls {
            targets:=idx.call_targets[call]
            for callee in targets {
                list:=parents[callee]; append(&list,call); parents[callee]=list
            }
        }
    }
    reached:=make(map[int]bool); seen:=make(map[int]bool)
    queue:=[dynamic]int{}; append(&queue,target)
    for head:=0;head<len(queue);head+=1 {
        entry:=queue[head]; if seen[entry] { continue }
        seen[entry]=true
        incoming:=parents[entry]
        for call in incoming { reached[call]=true; append(&queue,idx.call_sites[call].entry) }
    }
    return reached
}
// A reset at the start of a cache rebuild can retire the previous build.
// Trace only values actually stored beyond that invocation. Start the new
// invocation at the field itself so its old locals never appear in scope.
cleanup_previous_call :: proc(idx:^Cleanup_Index,s:^Cleanup_Search,reset:^Cleanup_Reset,alloc:Cleanup_Allocation,native_only:bool) -> []Cleanup_Access {
    if !cleanup_live_on_return(idx,alloc,native_only) { return nil }
    stored:[dynamic]Cleanup_Access
    reachable:=cleanup_flow(s,idx.forward,[]int{cleanup_fact(alloc.value,1)})
    for store in idx.stores {
        if store.site.entry==reset.site.entry && store.site.order>=alloc.site.order && cleanup_reached(reachable,store.value) &&
           cleanup_compatible(idx,alloc.site.path,store.site.path) { append(&stored,store) }
    }
    return stored[:]
}
// Procedures that a scoped reset's own procedure calls inside its region,
// with everything they call in turn.
cleanup_window :: proc(s:^Cleanup_Search,reset:^Cleanup_Reset) -> map[int]bool {
    idx:=s.index
    window:=make(map[int]bool); calls:=make([dynamic]int)
    graph:=Cleanup_Call_Window{root=reset.site.entry,edges=make(map[[2]int]bool)}
    procedures:=make(map[int]int)
    for record in idx.indirect { if record.mode==.Call { procedures[record.call]=record.callee } }
    // Copy each list: ranging over a missing map element dereferences nil.
    first:=idx.entry_calls[reset.site.entry]
    for call in first {
        site:=idx.call_sites[call]
        if site.order<=reset.since || !cleanup_before(idx,site,reset.site) { continue }
        append(&calls,call)
    }
    // A dispatcher can receive a different procedure on each call. Revisit
    // an indirect call when another in-scope path reaches its dispatcher.
    for {
        changed:=false
        for head:=0;head<len(calls);head+=1 {
            call:=calls[head]; targets:=idx.call_targets[call]
            pending:=false
            for target in targets { if !graph.edges[{call,target}] { pending=true; break } }
            if !pending { continue }
            feasible:map[int]bool
            if callee,indirect:=procedures[call]; indirect {
                search:=Cleanup_Search{index=idx}
                reach:=cleanup_flow(&search,idx.backward,[]int{cleanup_fact(callee,1)},{backward=true,window=&graph,site_entry=idx.call_sites[call].entry})
                if search.limited { s.limited=true }
                else {
                    feasible=make(map[int]bool,len(targets))
                    for fact in reach {
                        if fact%CLEANUP_LAYERS!=1 { continue }
                        if entry,ok:=idx.proc_objects[cleanup_fact_value(fact)]; ok { feasible[entry]=true }
                    }
                }
                if !search.limited && len(feasible)==0 { continue }
            }
            for target in targets {
                if graph.edges[{call,target}] || feasible!=nil && !feasible[target] { continue }
                graph.edges[{call,target}]=true; changed=true
                if window[target] || target==graph.root { continue }
                window[target]=true
                children:=idx.entry_calls[target]
                append(&calls,..children[:])
            }
        }
        if !changed { break }
    }
    return window
}
cleanup_query :: proc(idx:^Cleanup_Index,reset:^Cleanup_Reset,only_allocation:int,observation:^Cleanup_Observation=nil,
                      caller_reads:[]int=nil,projected:=false) -> Cleanup_Findings {
    result:Cleanup_Findings
    if reset.arena==0 { return result }
    result.items.allocator=context.allocator
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    s:=Cleanup_Search{index=idx}
    // Allocator values that can flow into the reset's arena.
    ancestors:=cleanup_flow(&s,idx.backward,[]int{cleanup_fact(reset.arena,0)},{backward=true})
    seeds:[dynamic]int
    has_native,other_backing:=false,false
    for fact in ancestors {
        id:=cleanup_fact_value(fact)
        if cleanup_native_temp(idx,id) { has_native=true }
        else if len(cleanup_edges(idx.backward,id).arcs)==0 { other_backing=true }
        if reset.default_temp_only {
            if fact%CLEANUP_LAYERS==0 && cleanup_native_temp(idx,id) { append(&seeds,fact) }
        } else if reset.allocator_cleanup {
            if fact%CLEANUP_LAYERS!=0 { continue }
            if idx.arena_values[id] { append(&seeds,fact) }
            if info:=idx.interfaces[id]; info!=nil && info.caps[.Free_All]!=.Unsupported && info.caps[.Free_All]!=.No_Effect {
                append(&seeds,fact,cleanup_fact(allocator_storage(idx,id),0))
            }
        } else if id==reset.arena || len(cleanup_edges(idx.backward,id).arcs)==0 {
            append(&seeds,fact)
        }
    }
    native_only:=has_native && !other_backing
    options:=Cleanup_Flow_Options{reset=reset}
    calls:=idx.entry_calls[reset.site.entry]
    for call in calls {
        site:=idx.call_sites[call]
        if cleanup_call_allowed(idx,reset,call) && cleanup_live_until(idx,{arena=reset.arena,site=site},reset.site,native_only)==GUARD_FALSE {
            if options.retired_calls==nil { options.retired_calls=make(map[int]bool) }
            options.retired_calls[call]=true
        }
    }
    arenas:=cleanup_flow(&s,idx.forward,seeds[:],options)
    previous_stores:=make(map[Source_Location]bool)
    window:map[int]bool; if reset.scoped { window=cleanup_window(&s,reset) }
    calls_to_reset:map[int]bool
    allocates:=make(map[int][dynamic]int)
    for alloc,i in idx.allocations {
        if i%256==0 && cleanup_stopping(idx) { result.limited=true; return result }
        if only_allocation>=0 && i!=only_allocation || observation!=nil && !observation.origins[i] { continue }
        if !cleanup_reached_at(arenas,alloc.arena,0) && !cleanup_reached_at(arenas,allocator_storage(idx,alloc.arena),0) { continue }
        if reset.scoped {
            // Only allocations made inside the region are retired.
            if alloc.site.entry==reset.site.entry {
                if alloc.site.order<=reset.since || !cleanup_before(idx,alloc.site,reset.site) { continue }
            } else if !window[alloc.site.entry] { continue }
        } else if !cleanup_before(idx,alloc.site,reset.site) {
            if (!reset.shared && !native_only) || alloc.site.order<=reset.site.order { continue }
            stores:=cleanup_previous_call(idx,&s,reset,alloc,native_only)
            if len(stores)>0 {
                if observation==nil { append(&result.items,Cleanup_Finding{.Prior_Allocation,alloc.site,i}) }
                else if observation.value==0 { result.match=.Possible }
                for store in stores {
                    if _,overwritten:=reset.bindings[store.slot]; overwritten { continue }
                    append(&seeds,cleanup_fact(cleanup_inventory_slot(idx,store.slot),1))
                    if !previous_stores[store.site.source] {
                        if observation==nil { append(&result.items,Cleanup_Finding{.Prior_Store,store.site,-1}) }
                        previous_stores[store.site.source]=true
                    }
                }
            }
            continue
        }
        live:=GUARD_UNKNOWN
        if alloc.site.entry==reset.site.entry {
            live=cleanup_live_until(idx,alloc,reset.site,native_only)
            if observation!=nil && observation.site.entry==alloc.site.entry {
                live=cleanup_and(&idx.conditions,live,observation.site.guard)
            }
            if live==GUARD_FALSE { continue }
        } else if native_only && !cleanup_live_on_return(idx,alloc,true) {
            if calls_to_reset==nil { calls_to_reset=cleanup_calls_to(idx,reset.site.entry) }
            can_run:=false
            outgoing:=idx.entry_calls[alloc.site.entry]
            for call in outgoing {
                site:=idx.call_sites[call]
                if calls_to_reset[call] && cleanup_before(idx,alloc.site,site) && cleanup_live_until(idx,alloc,site,true)!=GUARD_FALSE {
                    can_run=true; break
                }
            }
            if !can_run { continue }
        }
        // The allocator reached this site through calls that all precede the
        // reset (cleanup_call_allowed), so the allocation is retired by it.
        key:=alloc.arena
        if !cleanup_reached_at(arenas,key,0) { key=allocator_storage(idx,key) }
        allocated:=allocates[key]; append(&allocated,alloc.value); allocates[key]=allocated
        if observation==nil {
            evidence:=alloc.site
            if alloc.site.entry==reset.site.entry { evidence.guard=live }
            append(&result.items,Cleanup_Finding{.Allocation,evidence,i})
        } else {
            result.match=max(result.match,Cleanup_Reset_Match.Possible)
            if allocator_storage(idx,alloc.arena)==reset.arena && alloc.site.entry==observation.site.entry && live==GUARD_TRUE &&
               (!reset.default_temp_only || native_only) && (observation.value==0 || observation.value==alloc.value) {
                result.match=.Confirmed
            }
        }
    }
    // Follow the retired allocations from their allocators, so each one
    // returns only through the calls that passed its arena in. A selected
    // allocation is already identified and needs no further value search.
    values:Cleanup_Reached
    if observation==nil || observation.value!=0 {
        options.allocates=allocates; options.path=reset.site.path
        values=cleanup_flow(&s,idx.forward,seeds[:],options)
    }
    if observation!=nil {
        if observation.value!=0 {
            reached:=cleanup_reached(values,observation.value) if observation.store else cleanup_reached_at(values,observation.value,1)
            if binding,ok:=reset.bindings[observation.slot]; observation.store && ok && !cleanup_reached(values,binding.value) { reached=false }
            if !reached || observation.store && !cleanup_before(idx,observation.site,reset.site) ||
               observation.store && reset.scoped && observation.site.entry!=reset.site.entry && !window[observation.site.entry] ||
               observation.site.entry==reset.site.entry && cleanup_and(&idx.conditions,observation.site.guard,reset.site.guard)==GUARD_FALSE {
                result.match=.None
            }
        }
        if previous_stores[observation.site.source] { result.match=.Possible }
        if observation.site.guard!=GUARD_TRUE || len(observation.origins)>1 || s.limited || idx.reset_flow_limited { result.match=min(result.match,Cleanup_Reset_Match.Possible) }
        result.limited=s.limited || idx.reset_flow_limited
        return result
    }
    for _,binding in reset.bindings {
        if cleanup_reached(values,binding.value) { append(&result.items,Cleanup_Finding{.At_Reset,binding.site,-1}) }
    }
    // Caller projections consume only local bindings, reads and allocations.
    // External stores from a different entry are discarded by the merge.
    if !projected {
        for store in idx.stores {
            if store.site.entry==reset.site.entry || !cleanup_reached(values,store.value) { continue }
            if binding,overwritten:=reset.bindings[store.slot]; overwritten && !cleanup_reached(values,binding.value) { continue }
            append(&result.items,Cleanup_Finding{.External_Store,store.site,-1})
        }
    }
    count:=len(caller_reads) if projected else len(idx.reads)
    for i in 0..<count {
        use:=&idx.reads[caller_reads[i] if projected else i]
        if use.site.entry!=reset.site.entry || use.site.order<=reset.site.order || !cleanup_compatible(idx,reset.site.path,use.site.path) { continue }
        if !cleanup_reached(values,use.value) && !(use.unknown && use.contents!=0 && cleanup_reached(values,use.contents)) { continue }
        kind:=Cleanup_Kind.Unknown_Call if use.unknown else Cleanup_Kind.Later_Read
        append(&result.items,Cleanup_Finding{kind,use.site,-1})
    }
    result.limited=s.limited || idx.reset_flow_limited; return result
}
cleanup_findings :: proc(idx:^Cleanup_Index,reset_index:int,only_allocation: int = -1,observation:^Cleanup_Observation=nil) -> Cleanup_Findings {
    if reset_index<0 || reset_index>=len(idx.resets) { return {} }
    reset:=&idx.resets[reset_index]
    result:=cleanup_query(idx,reset,only_allocation,observation)
    result.limited=result.limited || memory_index_incomplete(idx)
    // For a direct parameter or inherited context allocator, review each
    // caller at the specific call with its actual allocator and live bindings.
    Finding_Key :: struct {kind:Cleanup_Kind,source:Source_Location}
    seen:map[Finding_Key]bool
    caller_entries,caller_allocations:map[int]bool
    if observation==nil {
        seen=make(map[Finding_Key]bool); caller_entries=make(map[int]bool); caller_allocations=make(map[int]bool)
    }
    caller_match:=Cleanup_Reset_Match.None
    observed_caller:=false
    reads:map[int][dynamic]int
    if observation==nil && len(reset.callers)>0 {
        for projection in reset.callers {
            entry:=idx.call_sites[projection.call].entry
            if entry!=reset.site.entry && projection.guard!=GUARD_FALSE { reads[entry]=nil }
        }
        if len(reads)>0 {
            for &use,i in idx.reads {
                if i%4096==0 && cleanup_stopping(idx) { result.limited=true; return result }
                if list:=&reads[use.site.entry]; list!=nil { append(list,i) }
            }
        }
    }
    for projection in reset.callers {
        if cleanup_stopping(idx) { result.limited=true; return result }
        call:=projection.call
        site:=idx.call_sites[call]; if site.entry==reset.site.entry { continue }
        if observation!=nil && observation.site.entry!=site.entry { continue }
        if observation!=nil { observed_caller=true } else { caller_entries[site.entry]=true }
        site.guard=projection.guard
        if site.guard==GUARD_FALSE { continue }
        caller:=Cleanup_Reset{site=site,arena=projection.arena,bindings=idx.call_bindings[call],allocator_cleanup=reset.allocator_cleanup}
        local_reads:=reads[site.entry]
        local:=cleanup_query(idx,&caller,only_allocation,observation,local_reads[:],true)
        result.limited=result.limited || local.limited
        if observation!=nil { caller_match=max(caller_match,local.match); continue }
        for item in local.items {
            if item.site.entry!=site.entry { continue }
            finding:=item
            #partial switch item.kind {
            case .Allocation: caller_allocations[item.allocation]=true; continue
            case .At_Reset: finding.kind=.Caller_Binding
            case .Later_Read: finding.kind=.Caller_Read
            case .Unknown_Call: finding.kind=.Caller_Unknown_Call
            case: continue
            }
            key:=Finding_Key{finding.kind,item.site.source}
            if !seen[key] { append(&result.items,finding); seen[key]=true }
        }
    }
    if observation!=nil {
        if observed_caller { result.match=min(caller_match,Cleanup_Reset_Match.Possible) }
        return result
    }
    for i:=len(result.items)-1;i>=0;i-=1 {
        item:=result.items[i]
        if item.kind==.Allocation && caller_entries[item.site.entry] && !caller_allocations[item.allocation] { unordered_remove(&result.items,i) }
    }
    slice.sort_by(result.items[:],proc(a,b:Cleanup_Finding)->bool {
        if a.kind!=b.kind { return a.kind<b.kind }
        if a.site.source.file!=b.site.source.file { return a.site.source.file<b.site.source.file }
        if a.site.source.offset!=b.site.source.offset { return a.site.source.offset<b.site.source.offset }
        return a.site.label<b.site.label
    })
    return result
}

// Negative evidence requires complete discovery even when no candidate
// was found. Keep positive witnesses alongside the limitation.
memory_index_incomplete :: proc(idx:^Cleanup_Index)->bool {
    return idx.return_limited || idx.handoff_limited || idx.type_limited ||
           idx.reset_flow_limited || idx.points_limited || idx.allocator_limited || idx.conditions.limited || cleanup_stopping(idx)
}

// Allocator inventories narrow the search. Each displayed reset must also
// reach this allocation or the value received by this particular store.
memory_reset_evidence :: proc(idx:^Cleanup_Index,o:^Memory_Overview,subject:Memory_Reset_Subject,allocator: int = -1) -> Memory_Reset_Evidence {
    result:=Memory_Reset_Evidence{limited=o.limited || memory_index_incomplete(idx),confirmed=make([dynamic]int),possible=make([dynamic]int)}
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    observation:=Cleanup_Observation{origins=make(map[int]bool)}
    i:=subject.index
    switch subject.kind {
    case .None: return result
    case .Allocation: observation.site=idx.allocations[i].site; observation.origins[i]=true
    case .Store:
        store:=idx.stores[i]; observation.site=store.site; observation.value=store.value
        observation.store=true; observation.slot=store.slot
    case .Release:
        release:=idx.releases[i]; observation.site=release.site; observation.value=release.value
    }
    if subject.kind!=.Allocation {
        seeds:[dynamic]int
        memory_value_seeds(&seeds,observation.value,observation.store)
        search:=Cleanup_Search{index=idx}
        reachable:=cleanup_flow(&search,idx.backward,seeds[:],{backward=true})
        for alloc,ai in idx.allocations { if cleanup_reached_at(reachable,alloc.value,1) { observation.origins[ai]=true } }
        result.limited=result.limited || search.limited
    }
    if len(observation.origins)==0 { return result }
    candidates:=make([]bool,len(idx.resets))
    for group,gi in o.allocators {
        if allocator>=0 && gi!=allocator || observation.store && !slice.contains(group.stores[:],i) { continue }
        for ai in group.allocations {
            if !observation.origins[ai] { continue }
            for ri in group.resets { candidates[ri]=true }
            break
        }
    }
    for candidate,ri in candidates {
        if cleanup_stopping(idx) { result.limited=true; return result }
        if !candidate { continue }
        findings:=cleanup_findings(idx,ri,observation=&observation)
        result.limited=result.limited || findings.limited
        switch findings.match {
        case .None:
        case .Possible: append(&result.possible,ri)
        case .Confirmed: append(&result.confirmed,ri)
        }
    }
    return result
}
