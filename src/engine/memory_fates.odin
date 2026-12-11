package engine

import "core:slice"
import "base:runtime"
import "core:mem"

// Each search records a finite graph of caller frames at the allocation.
// Read the graphs together, one actual call site at a time. Frame 0 accepts
// any remaining caller stack. An empty set excludes that observation.
Memory_Fate_Trace :: enum { Allocator, Other_Allocator, Owner, Release, Possible, Store, Escape, Discard }
Memory_Trace_Frames :: [Memory_Fate_Trace][]int
Memory_Trace_Graphs :: [Memory_Fate_Trace]^Cleanup_Origins
MEMORY_OPEN_FRAME := [1]int{0}

// Resolve the value released by free(call(...)) through local return and
// assignment edges. Keep the call frame when tracing a callee allocation,
// and use this invocation's actual for a returned formal. Other kinds of
// flow continue through the normal interprocedural search.
cleanup_released_results :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    created:=make(map[int]Cleanup_Allocation,len(idx.allocations),b.scratch)
    for a in idx.allocations { created[a.value]=a }
    operands:=cleanup_receiver_operands(b)
    truncated:=make(map[int]bool,b.scratch)
    seen:=make(map[int]bool,b.scratch)
    for release in idx.releases {
        call:=release.evidence
        targets:=idx.call_targets[call]
        if len(targets)!=1 || seen[call] { continue }
        seen[call]=true
        entry:=targets[0]; result:=b.procs[entry].result
        origins:=make(map[int]Cleanup_Predicate,b.scratch)
        work:=make([dynamic]Container_Source,b.scratch); append(&work,{result,GUARD_TRUE})
        complete:=true; has_formal,has_fresh,shifted:=false,false,false
        for head:=0; head<len(work); head+=1 {
            node:=work[head]
            from,formal:=idx.release_params[node.value]
            a,fresh:=created[node.value]
            if formal && from[0]==entry || fresh && a.site.entry==entry {
                has_formal=has_formal || formal; has_fresh=has_fresh || fresh
                if offset:=b.call_offsets[{call,node.value}]; formal && offset!=.Base {
                    node.guard=cleanup_address_guard(idx,offset,node.guard)
                    shifted=true
                }
                previous,known:=origins[node.value]
                origins[node.value]=cleanup_or(&idx.conditions,previous,node.guard) if known else node.guard
                continue
            }
            edges:=cleanup_edges(idx.backward,node.value)
            if len(edges.arcs)==0 { complete=false; break }
            if len(work)+len(edges.arcs)>128 {
                truncated[call]=true
                idx.return_limited=true
                complete=false
                break
            }
            for arc in edges.arcs {
                edge:=cleanup_bound(edges,arc)
                if edge.call!=0 || edge.kind!=.Flow { complete=false; break }
                guard:=node.guard
                if edge.evidence!=0 { guard=cleanup_and(&idx.conditions,guard,idx.evidence[edge.evidence-1].site.guard) }
                if offset:=b.return_offsets[edge.evidence]; offset!=.Base {
                    guard=cleanup_address_guard(idx,offset,guard)
                    shifted=true
                }
                if guard!=GUARD_FALSE { append(&work,{edge.to,guard}) }
            }
            if !complete { break }
        }
        // A guarded formal can also be the only non-nil return. A false
        // substitution must leave an explicit empty set of release origins.
        if !complete || !has_formal && !shifted { continue }
        if !shifted && !has_fresh && len(origins)==1 {
            for _,guard in origins { if guard==GUARD_TRUE { complete=false } }
            if !complete { continue }
        }
        covered:=GUARD_FALSE
        for value,guard in origins {
            if _,formal:=idx.release_params[value]; formal && operands[{call,value}]==0 { complete=false; break }
            if cleanup_and(&idx.conditions,covered,guard)!=GUARD_FALSE { complete=false; break }
            covered=cleanup_or(&idx.conditions,covered,guard)
        }
        if !complete { continue }
        memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
        sources:=make([dynamic]Cleanup_Return_Source,0,len(origins))
        for value,condition in origins {
            selected:=cleanup_substitute_guard(b,condition,call,&memo)
            if selected==GUARD_FALSE { continue }
            if a,fresh:=created[value]; fresh {
                // A matched return edge preserves this particular caller
                // when several calls share the allocation statement.
                returned:=cleanup_id(idx); cleanup_link(idx,value,returned,-call)
                append(&sources,{returned,selected,cleanup_substitute_guard(b,a.site.guard,call,&memo)})
            } else { append(&sources,{operands[{call,value}],selected,GUARD_TRUE}) }
        }
        idx.return_sources[call]=sources[:]
    }
    for &release in idx.releases {
        // A fallback flow can still witness a release, but cannot prove it
        // selected this actual argument on every return path.
        if truncated[release.evidence] { release.guard=cleanup_and(&idx.conditions,release.guard,GUARD_UNKNOWN) }
        if sources,known:=idx.return_sources[release.evidence]; known && len(sources)==0 {
            release.guard=GUARD_FALSE
        }
    }
}
memory_frames :: proc(graph:^Cleanup_Origins,key:int) -> []int {
    list:=graph.frames[key]
    return list[:]
}

// A type-wide field slot can lend a local allocation an unrelated escape
// and even a possible free. Keep those alternatives, but also account for
// a concrete return to a blank in the allocating procedure. Require the
// same invocation on the field input and result, with a single known read.
memory_discarded_field :: proc(idx:^Cleanup_Index,a:Cleanup_Allocation)->int {
    writes:=cleanup_edges(idx.forward,a.value)
    for arc in writes.arcs {
        w:=cleanup_bound(writes,arc)
        if w.kind!=.Flow || w.call!=0 || w.evidence==0 || idx.evidence[w.evidence-1].kind!=.Field_Store ||
           idx.uncertain_receiver[w.to] || idx.shared[w.to] { continue }
        inputs:=cleanup_edges(idx.forward,w.to)
        for input in inputs.arcs {
            arg:=cleanup_bound(inputs,input)
            call:=arg.call
            if call<=0 || arg.kind!=.Flow || idx.discarded_results[call]!=call ||
               len(idx.call_targets[call])!=1 || idx.call_sites[call].entry!=a.site.entry ||
               idx.uncertain_receiver[arg.to] || idx.shared[arg.to] { continue }
            results:=cleanup_edges(idx.backward,call)
            if len(results.arcs)!=1 { continue }
            result:=cleanup_at(results,0)
            if result.call!=call || result.kind!=.Flow { continue }
            returns:=cleanup_edges(idx.backward,result.to)
            if len(returns.arcs)!=1 { continue }
            read:=cleanup_at(returns,0)
            if read.kind==.Flow && read.call==0 && !idx.fallback[read.to] &&
               idx.field_origin[read.to]==arg.to { return call }
        }
    }
    return 0
}

// A locally discarded field has no outer caller path. Ordinary factory
// discards do, unless the path was truncated by the evidence budget.
memory_local_field_drop :: proc(x:Memory_Outcome)->bool {
    return x.fate==.Unreleased && x.result=="_" && x.call!=0 && x.path==nil && !x.limited
}

memory_origins :: proc(s:^Cleanup_Search,seeds:[]int,facts:map[int]int,roles:[]u8=nil,allocator_inputs:[]bool=nil,definite_receivers:=false,profile:=Bench_Allocation.Backward,owner:= -1) -> Cleanup_Origins {
    q:=Cleanup_Origin_Query{facts=facts,allocator=context.allocator}
    search:=Cleanup_Search{index=s.index,first_state=s.first_state,attempt=s.attempt}
    if allocator_inputs!=nil { _=cleanup_flow(&search,s.index.forward,seeds,{relevant=allocator_inputs,origins=&q},profile=profile,owner=owner) }
    else { _=cleanup_flow(&search,s.index.backward,seeds,{backward=true,roles=roles,origins=&q,definite_receivers=definite_receivers},profile=profile,owner=owner) }
    q.result.limited=search.limited; s.limited=s.limited || search.limited
    return q.result
}

memory_release_origins :: proc(s:^Cleanup_Search,effects:[]Memory_Release_Effect,facts:map[int]int,roles:[]u8) -> (Cleanup_Origins,Cleanup_Origins) {
    bench_begin:=bench_now(); defer bench_end(.release_origins,bench_begin)
    idx:=s.index
    // Splitting a release can fill the entire flow budget. These buffers
    // are not part of either returned origin graph.
    heap:=runtime.heap_allocator()
    coverage:=make(map[[2]int]Cleanup_Predicate,heap)
    definite:=make([dynamic]int,heap)
    possible:=make([dynamic]int,heap)
    Work :: struct { value:int, guard:Cleanup_Predicate }
    work:=make([dynamic]Work,heap)
    defer { delete(work); delete(coverage); delete(definite); delete(possible) }
    split_limited:=false
    for release,i in idx.releases {
        if release.evidence==0 { continue }
        if effects[i]!=.Effective && effects[i]!=.Possible { continue }
        // A post-loop release acts on the version selected at that exit.
        // Distribute its guard before seeding reachability. Otherwise a free
        // of the last pointer looks like a free of every overwritten pointer.
        guard:=release.guard
        if _,paired:=idx.ownership_targets[i]; paired { guard=GUARD_TRUE } // filtered per value and call
        clear(&work); append(&work,Work{release.evidence,guard})
        for head:=0;head<len(work);head+=1 {
            item:=work[head]
            if item.value==0 || item.guard==GUARD_FALSE { continue }
            if choices,ok:=idx.return_sources[item.value]; ok {
                if len(work)+len(choices)>CLEANUP_FLOW_LIMIT { s.limited=true; split_limited=true; break }
                for choice in choices {
                    selected:=cleanup_and(&idx.conditions,item.guard,choice.selected)
                    if selected==GUARD_FALSE { continue }
                    // A conditional allocation can be released on every path
                    // where it exists. A caller's pre-existing operand can
                    // also survive on paths returning the other alternative.
                    if cleanup_and(&idx.conditions,choice.created,-selected)==GUARD_FALSE { selected=GUARD_TRUE }
                    append(&work,Work{choice.value,selected})
                }
                continue
            }
            if ri,resized:=idx.resize_results[item.value]; resized {
                ev:=idx.allocator_resizes[ri]
                if len(work)>=CLEANUP_FLOW_LIMIT { s.limited=true; split_limited=true; break }
                append(&work,Work{ev.old,cleanup_and(&idx.conditions,item.guard,ev.success)})
                continue
            }
            if sources,ok:=idx.container_sources[item.value]; ok {
                if len(work)+len(sources)>CLEANUP_FLOW_LIMIT { s.limited=true; split_limited=true; break }
                for source in sources { append(&work,Work{source.value,cleanup_and(&idx.conditions,item.guard,source.guard)}) }
                continue
            }
            if choice,ok:=idx.loop_choices[item.value]; ok {
                if len(work)>CLEANUP_FLOW_LIMIT { s.limited=true; split_limited=true; break }
                for value,j in choice.value {
                    // Only layer-one values can be release seeds. A branch
                    // outside the forward allocation closure cannot cover
                    // an allocation. Avoid spending condition nodes on it.
                    if value==0 || roles[value] & (1<<1)==0 { continue }
                    append(&work,Work{value,cleanup_and(&idx.conditions,item.guard,choice.guard[j])})
                }
                continue
            }
            if effects[i]==.Possible || item.guard!=GUARD_TRUE { memory_value_seeds(&possible,item.value,false) }
            if effects[i]==.Effective {
                key:=[2]int{release.site.entry,item.value}
                if previous,ok:=coverage[key]; ok { coverage[key]=cleanup_or(&idx.conditions,previous,item.guard) }
                else { coverage[key]=item.guard }
            }
        }
    }
    for key,guard in coverage { if guard==GUARD_TRUE { memory_value_seeds(&definite,key[1],false) } }
    for alloc in idx.allocations {
        if guard,ok:=coverage[{alloc.site.entry,alloc.value}]; ok && cleanup_and(&idx.conditions,alloc.site.guard,-guard)==GUARD_FALSE {
            memory_value_seeds(&definite,alloc.value,false)
        }
    }
    bench_end(.release_seeds,bench_begin)
    freed:=memory_origins(s,definite[:],facts,roles,definite_receivers=true,profile=.Definite)
    // Definite releases reached only through a may-write can account for a
    // possible release. A separate exact path still takes precedence.
    if len(idx.uncertain_receiver)>0 { append(&possible,..definite[:]) }
    maybe:=memory_origins(s,possible[:],facts,roles,profile=.Possible); maybe.limited=maybe.limited || split_limited
    return freed,maybe
}

memory_callers :: proc(idx:^Cleanup_Index) -> map[int][dynamic]int {
    callers:=make(map[int][dynamic]int)
    for call,targets in idx.call_targets {
        for entry in targets {
            list:=callers[entry]; append(&list,call); callers[entry]=list
        }
    }
    for _,&list in callers { slice.sort(list[:]) }
    return callers
}

memory_frames_at_call :: proc(frames:[]int,graph:^Cleanup_Origins,call:int,cache:^Memory_Trace_Cache=nil) -> []int {
    if len(frames)==0 || slice.contains(frames,0) { return frames }
    next:[dynamic]int
    for frame in frames {
        parents:=graph.parents[frame]
        // Short contiguous rows cost less to scan than to materialize,
        // including the common one-layer factory with many direct calls.
        if cache!=nil && len(parents)>=192 {
            if table:=memory_parent_index(cache,graph,frame,parents); table!=nil {
                row:=table[call]
                if len(row)>0 && row[0]==0 { return MEMORY_OPEN_FRAME[:] }
                if len(frames)==1 { return row[:] }
                for x in row { memory_append_unique(&next,x) }
                continue
            }
        }
        when MEMORY_BENCH { bench_parent_edges+=len(parents) }
        for parent in parents {
            if parent.call!=call { continue }
            if parent.entry==0 { return MEMORY_OPEN_FRAME[:] }
            memory_append_unique(&next,parent.entry)
        }
    }
    slice.sort(next[:]); return next[:]
}

// A terminal fate is valid for every remaining stack accepted by the
// allocator and owner. An unresolved higher-priority observation must be
// followed before a lower-priority fate can be chosen.
memory_terminal_fate :: proc(frames:Memory_Trace_Frames,kind:Memory_Allocator_Kind,individual:bool) -> (Memory_Fate,bool) {
    if kind==.Temp { return .Temp,true }
    if individual {
        for trace in ([2]Memory_Fate_Trace{.Release,.Possible}) {
            if len(frames[trace])!=0 { return .Released if trace==.Release else .Possibly_Released,slice.contains(frames[trace],0) }
        }
    }
    if kind==.Arena { return .Arena,true }
    if len(frames[.Store])!=0 { return .Stored,slice.contains(frames[.Store],0) }
    if len(frames[.Escape])!=0 { return .Handed_Off,slice.contains(frames[.Escape],0) }
    if kind==.Caller { return .Unresolved,true }
    return .Unreleased,true
}

memory_trace_outcomes :: proc(s:^Cleanup_Search,callers:map[int][dynamic]int,entry,group:int,kind:Memory_Allocator_Kind,individual:bool,
                              graphs:Memory_Trace_Graphs,initial:Memory_Trace_Frames,show_allocator_call:bool,retain:=mem.Allocator{},require_allocator:=false,
                              cache:^Memory_Trace_Cache=nil) -> []Memory_Outcome {
    local:=Memory_Trace_Cache{allocator=context.allocator}
    cache:=cache if cache!=nil else &local
    trace_clock:=bench_now(); defer bench_end(.trace_tasks,trace_clock)
    when MEMORY_BENCH {
        base_edges:=bench_parent_edges
        defer bench_add(.parent_edges,bench_parent_edges-base_edges)
    }
    query:Memory_Procedure_Query
    if s.index!=nil && s.index.increment!=nil && retain.procedure!=nil && !require_allocator {
        query={idx=s.index,callers=callers,graphs=graphs}
        if result,ok:=memory_procedure_lookup(&query,entry,group,kind,individual,show_allocator_call,initial,retain,cache); ok { return result }
    }
    inspected,comparisons:=0,0
    defer { bench_add(.trace_states,inspected); bench_add(.frame_comparisons,comparisons) }
    State :: struct { entry,call,parent,discard:int, frames:Memory_Trace_Frames, selection:Cleanup_Predicate, prior:int }
    queue:=[dynamic]State{}; append(&queue,State{entry,0,-1,0,initial,GUARD_TRUE,0})
    seen:=make(map[[4]int]int)
    emitted:=make(map[Memory_Outcome]bool)
    result:[dynamic]Memory_Outcome
    for head:=0;head<len(queue);head+=1 {
        if head>=CLEANUP_FLOW_LIMIT { bench_add(.trace_limits,1); s.limited=true; append(&result,Memory_Outcome{allocator=group,fate=.Unresolved,limited=true}); break }
        state:=queue[head]; frames:=state.frames
        when MEMORY_BENCH { inspected+=1 }
        if len(frames[.Allocator])==0 || len(frames[.Owner])==0 { continue }
        allocator_open:=slice.contains(frames[.Allocator],0)
        owner_open:=slice.contains(frames[.Owner],0)
        fate,terminal:=memory_terminal_fate(frames,kind,individual)
        // An ignored result identifies the receiving call. Keep that location
        // even when the allocator can only be distinguished farther up-stack.
        if fate==.Unreleased && len(frames[.Discard])!=0 && !slice.contains(frames[.Discard],0) { terminal=false }
        distinguished:=len(frames[.Other_Allocator])==0 || allocator_open && slice.contains(frames[.Other_Allocator],0)
        if terminal && (allocator_open || owner_open && !require_allocator) && (!show_allocator_call || distinguished) {
            limited:=false
            if fate==.Unreleased {
                for graph in graphs { if graph!=nil && graph.limited { fate=.Unresolved; limited=true; break } }
            }
            item:=Memory_Outcome{allocator=group,call=state.call,fate=fate,limited=limited}
            if fate==.Unreleased && state.discard!=0 { item.call=state.discard; item.result="_" }
            if !emitted[item] {
                emitted[item]=true
                if retain.procedure!=nil {
                    bench_add(.trace_paths,1)
                    depth:=0
                    for i:=head;queue[i].call!=0;i=queue[i].parent {
                        if depth==MEMORY_EVIDENCE_CALL_DEPTH { item.limited=true; item.path=nil; break }
                        if depth==0 && queue[i].parent==0 {
                            // A single direct call has no outer suffix to share.
                            item.path=new(Memory_Call_Path,retain)
                            item.path.call=queue[i].call
                        } else {
                            item.path=memory_trace_path(cache,queue[i].call,item.path,retain)
                        }
                        depth+=1
                    }
                }
                append(&result,item)
            }
            continue
        }
        // Bucket by the ordered role vectors. Resolve collisions against
        // the original queue entries, never by the fingerprint alone.
        signature:=0
        for list in frames {
            signature=signature*31+len(list)
            for id in list { signature=signature*31+id }
        }
        key:=[4]int{state.entry,int(state.selection),state.discard,signature}
        first:=seen[key]; repeated:=false
        for pos:=first;pos!=0;pos=queue[pos-1].prior {
            when MEMORY_BENCH { comparisons+=1 }
            prior:=&queue[pos-1].frames
            equal:=true
            for trace in Memory_Fate_Trace { if !slice.equal(prior[trace],frames[trace]) { equal=false; break } }
            if equal { repeated=true; break }
        }
        if repeated { continue }
        queue[head].prior=first; seen[key]=head+1
        if query.active { memory_procedure_read(&query,state.entry,frames) }
        incoming:=callers[state.entry]
        for call in incoming {
            selected:=state.selection
            if abs(selected)>1 {
                bench_add(.trace_guards,1)
                selected=memory_trace_guard(cache,s.index,selected,call)
            }
            if guard,ok:=s.index.target_selection[{call,state.entry}]; ok { selected=cleanup_and(&s.index.conditions,selected,guard) }
            if selected==GUARD_FALSE { continue }
            next:Memory_Trace_Frames
            next[.Allocator]=memory_frames_at_call(frames[.Allocator],graphs[.Allocator],call,cache)
            if len(next[.Allocator])==0 { continue }
            next[.Owner]=memory_frames_at_call(frames[.Owner],graphs[.Owner],call,cache)
            if len(next[.Owner])==0 { continue }
            for trace in Memory_Fate_Trace {
                if trace==.Allocator || trace==.Owner { continue }
                next[trace]=memory_frames_at_call(frames[trace],graphs[trace],call,cache)
            }
            discard:=state.discard
            if !slice.contains(frames[.Discard],0) && slice.contains(next[.Discard],0) {
                if call in s.index.discarded_results { discard=call }
                else {
                    extra:=s.index.additional_results[call]
                    for value in extra { if s.index.discarded_results[value]==call { discard=call; break } }
                }
            }
            append(&queue,State{s.index.call_sites[call].entry,call,head,discard,next,selected,0})
        }
    }
    if query.active { memory_procedure_save(&query,result[:]) }
    return result[:]
}

// A call can return several values, or allocate temporary memory internally.
// Name an assignment only when that particular result carries the allocation.
memory_name_results :: proc(s:^Cleanup_Search,alloc:Cleanup_Allocation,outcomes:[]Memory_Outcome,ai:int,pending:^[dynamic]Memory_Name_Request,transfers:^Cleanup_Transfers=nil) {
    bench_begin:=bench_now(); defer bench_end(.named_results,bench_begin)
    idx:=s.index
    results:[dynamic]int
    for x in outcomes {
        if x.call==0 || x.result=="_" { continue }
        extra:=idx.additional_results[x.call]
        for j in 0..=len(extra) {
            id:=x.call if j==0 else extra[j-1]
            if name:=idx.call_result_names[id]; name!="" && name!="_" { append(&results,id) }
        }
    }
    if len(results)==0 { return }
    // Most returned values reach their assignment in a few steps. A short
    // forward probe can answer those without slicing the entire project.
    seed:=[]int{cleanup_fact(alloc.value,1)}
    probe:=Cleanup_Search{index=idx,first_state=s.first_state}
    bench_add(.name_ids,len(results))
    timer:=bench_now()
    before:=bench_flow_states()
    reached:Cleanup_Reached
    if transfers!=nil { reached=cleanup_transfer_flow(transfers,&probe,seed,limit=4096) }
    else { reached=cleanup_flow(&probe,idx.forward,seed,work_limit=4096) }
    bench_end(.name_probe,timer)
    bench_add(.name_probe_states,bench_flow_states()-before)
    if probe.limited {
        for id in results {
            if cleanup_reached(reached,id) { continue }
            // Results were built in per-allocation scratch. Only misses
            // need an owned seed vector until the batch is solved.
            append(pending,Memory_Name_Request{ai,slice.clone(results[:],pending.allocator)})
            return
        }
    }
    memory_apply_names(idx,outcomes,reached)
}

memory_outcome_site :: proc(idx:^Cleanup_Index,allocation:int,outcome:Memory_Outcome) -> Cleanup_Site {
    if outcome.call==0 { return idx.allocations[allocation].site }
    site:=idx.call_sites[outcome.call]
    if outcome.result!="" && outcome.result!="_" { site.label=outcome.result }
    return site
}
