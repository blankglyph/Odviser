package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:sync"
import "core:thread"
import ast "core:odin/ast"

// Evidence indices and selections belong to one catalog/overview generation.
// Construct the lookup once. Each query returns one supported witness, owns
// only steps, and borrows source text and predicate IDs from that generation.
Memory_Evidence_Kind :: enum {
    Allocator, Allocation, Assignment, Field_Store, Container_Store, Container_Remove, Static_Storage, Local_Storage, Backing_Borrow, Backing_Move, Element,
    Argument, Return, Result, Call_Write, Callback, Thread, Condition, Release, Release_Attempt,
    Reset, Use, Payload_Copy, Invalid_Wait, Completion, Completion_Check, Cancellation, Scope_End, Drop, Loop_Back, Ownership_Transfer, Opaque_Call, Allocator_Lifetime, Warning,
}
Memory_Evidence_Step :: struct {
    kind:Memory_Evidence_Kind, site:Cleanup_Site, call:int,
}
MEMORY_FOREIGN_STOP :: "Foreign procedure · unknown effects on memory"
Memory_Evidence_Stop :: enum {
    Complete, No_Release_Observed, Allocator_Managed, Opaque_Call, External_Result,
    Shared_Storage, Async_Order, Unknown_Origin, Unknown_Continuation, Search_Limit, Invalid_Selection,
}
Memory_Evidence_Selection :: struct {
    kind:enum { Outcome, Warning, Store, Ownership, Async, Borrow, Field_Write, Field_Release, Other_Branch }, index,outcome:int, // Other_Branch uses the same allocation/outcome indices as Outcome
}
Memory_Lifetime_State :: enum { None, Traced, Conditional, No_Match, Incomplete }
Memory_Lifetime_Evidence :: struct {
    state:Memory_Lifetime_State,
    reset:int, // one-based operation in Cleanup_Index.resets, only for a witnessed reset
    stop:Memory_Evidence_Stop,
}
memory_managed_fate :: proc(fate:Memory_Fate) -> bool { return fate==.Temp || fate==.Arena }
memory_lifetime_label :: proc(state:Memory_Lifetime_State) -> string {
    switch state {
    case .None: return ""
    case .Traced: return "Reset traced"
    case .Conditional: return "Conditional reset"
    case .No_Match: return "No matching reset"
    case .Incomplete: return "Search stopped early"
    }
    return ""
}
Memory_Evidence :: struct {
    selection:Memory_Evidence_Selection,
    ownership:int, // one-based field ownership witness
    allocation,allocator,call:int, fate:Memory_Fate, possible:bool,
    outcome_record:int, // one-based when this witness follows an exact allocation outcome
    steps:[dynamic]Memory_Evidence_Step, stop:Memory_Evidence_Stop, work:int,
    stop_reason:string, // more specific than the broad stop category, when supported
    lifetime:Memory_Lifetime_Evidence,
    release_reasons:bit_set[Memory_Release_Reason],
    branch,release_condition:Memory_Branch_Witness,
}
Memory_Release_Reason :: enum { Conditional, Allocator, Allocation_Order, Object_Identity, Tracker_Record, Resize_Route, Address }
Memory_Branch_Witness :: struct { site:Cleanup_Site, taken:bool } // source is empty without a supported fork
memory_outcome_selection :: proc(s:Memory_Evidence_Selection)->bool { return s.kind==.Outcome || s.kind==.Other_Branch }
Memory_Evidence_Observation :: struct { kind:enum { Read, Store, Release, Allocation, Binding, Removal }, index:int }
Evidence_Reset_Candidate :: struct { index,call:int, guard:Cleanup_Predicate }
Memory_Evidence_Index :: struct {
    index:^Cleanup_Index, overview:^Memory_Overview,
    observations:map[int][dynamic]Memory_Evidence_Observation,
    seeds:map[[2]int]bool, modes:map[int]Cleanup_Indirect_Mode,
    resets:map[int][dynamic]Evidence_Reset_Candidate,
    targets:map[[2]int]bool,
    memberships:map[[2]int]bool,
    results:map[int][dynamic]int,
    returning_arms:map[int][dynamic]int, // explicit conditional return paths by procedure
}
MEMORY_EVIDENCE_WORK_LIMIT :: 16384 // per phase of one witness
MEMORY_EVIDENCE_CALL_DEPTH :: 32

memory_source_site :: proc(r:^Cleanup_Reader,n:^ast.Node,label:string,binding:int) -> Cleanup_Site {
    return {r.entry,location(n),source_slice(r.b.catalog.entries[r.entry].file,n),label,r.order^,r.path,r.deferred,r.guard,r.defer_run,binding}
}
memory_add_evidence :: proc(idx:^Cleanup_Index,kind:Memory_Evidence_Kind,site:Cleanup_Site,call:=0) -> int {
    append(&idx.evidence,Memory_Evidence_Step{kind,site,call}); return len(idx.evidence)
}
memory_record_evidence :: proc(r:^Cleanup_Reader,n:^ast.Node,kind:Memory_Evidence_Kind,label:string,binding:int,call:=0) -> int {
    return memory_add_evidence(r.b.index,kind,memory_source_site(r,n,label,binding),call)
}
memory_guard_evidence :: proc(r:^Cleanup_Reader,binding:int,guard:Cleanup_Predicate,condition:^ast.Expr=nil) -> int {
    if binding==0 && guard==GUARD_TRUE { return 0 }
    site:=Cleanup_Site{entry=r.entry,order=r.order^,path=r.path,guard=guard,binding=binding}
    if condition!=nil { site.source=location(condition); site.text=source_slice(r.b.catalog.entries[r.entry].file,condition) }
    else if binding!=0 { source:=r.b.index.evidence[binding-1].site; site.source=source.source; site.text=source.text }
    return memory_add_evidence(r.b.index,.Condition,site)
}

memory_evidence_index :: proc(idx:^Cleanup_Index,o:^Memory_Overview) -> Memory_Evidence_Index {
    e:=Memory_Evidence_Index{index=idx,overview=o}
    add :: proc(e:^Memory_Evidence_Index,value:int,ob:Memory_Evidence_Observation) {
        if value==0 { return }
        list:=e.observations[value]; append(&list,ob); e.observations[value]=list
    }
    for a,i in idx.allocations { add(&e,a.value,{.Allocation,i}) }
    for b in idx.local_bindings { add(&e,b[0],{.Binding,b[1]}) }
    for r,i in idx.releases {
        value:=idx.ownership_targets[i] if i in idx.ownership_targets else r.value
        add(&e,value,{.Release,i})
    }
    for s,i in idx.stores { add(&e,s.value,{.Store,i}) }
    for item,i in idx.container_removals { add(&e,item.value,{.Removal,i}) }
    for r,i in idx.reads {
        add(&e,r.value,{.Read,i})
        if r.contents!=r.value { add(&e,r.contents,{.Read,i}) }
    }
    for a,i in o.allocators {
        for seed in a.seeds { e.seeds[{i,seed}]=true }
        for ai in a.allocations { e.memberships[{i,ai}]=true }
    }
    for record in idx.indirect { e.modes[record.call]=record.mode }
    for call,entries in idx.call_targets { for entry in entries { e.targets[{call,entry}]=true } }
    for value,entry in idx.results { list:=e.results[entry]; append(&list,value); e.results[entry]=list }
    for _,&values in e.results { slice.sort(values[:]) }
    for p,exit in idx.exits {
        condition,ok:=idx.type_memory.conditions[p]
        if exit!= -1 || !ok { continue }
        list:=e.returning_arms[condition.entry]; append(&list,p); e.returning_arms[condition.entry]=list
    }
    // Each candidate can consume predicate and evidence work before a
    // preferable branch is found. Use path creation order for every query.
    for _,&arms in e.returning_arms { slice.sort(arms[:]) }
    for r,i in idx.resets {
        list:=e.resets[r.arena]; append(&list,Evidence_Reset_Candidate{i,0,r.site.guard}); e.resets[r.arena]=list
        for c in r.callers {
            projected:=e.resets[c.arena]; append(&projected,Evidence_Reset_Candidate{i,c.call,c.guard}); e.resets[c.arena]=projected
        }
    }
    return e
}

// Search states use matched calls in both directions. Frame zero is an
// unindexed outer context. A selected call spine is closed at its outer end.
Evidence_Frame :: struct { call,outer,depth:int }
Evidence_Key :: struct { fact,frame,entry,order:int, guard:Cleanup_Predicate }
// Search nodes borrow immutable source sites from the index. Only a step
// selected for a witness needs its own copy of the location and source text.
Evidence_Link :: struct { kind:Memory_Evidence_Kind, site:^Cleanup_Site, call:int }
evidence_link_site :: proc(link:Evidence_Link) -> Cleanup_Site {
    if link.site!=nil { return link.site^ }
    return {}
}
evidence_link_step :: proc(link:Evidence_Link) -> Memory_Evidence_Step {
    return {link.kind,evidence_link_site(link),link.call}
}
evidence_has_site :: proc(link:Evidence_Link) -> bool {
    return link.site!=nil && link.site.source.file!=""
}
Evidence_Node :: struct { using key:Evidence_Key, parent,outer_call,binding_call:int, edge:Evidence_Link }
// Keys already live in the FIFO. Use one-based node offsets as the
// collision table and check the full key, including guard and call frame.
Evidence_Queue :: struct { nodes:[dynamic]Evidence_Node, seen:[dynamic]int }

evidence_hash :: #force_inline proc(k:Evidence_Key)->u64 {
    h:=u64(k.fact)*0x9e3779b97f4a7c15 + u64(k.frame)
    h=(h~(u64(k.entry)<<17)~u64(k.order))*0xbf58476d1ce4e5b9 + u64(k.guard)
    h~=h>>32; h*=0x94d049bb133111eb
    return h~(h>>31)
}

evidence_clear :: proc(q:^Evidence_Queue) {
    clear(&q.nodes)
    for &slot in q.seen { slot=0 }
}

evidence_insert :: proc(q:^Evidence_Queue,key:Evidence_Key)->bool {
    if (len(q.nodes)+1)*3>2*len(q.seen) {
        resize(&q.seen,max(16,2*len(q.seen)))
        for &slot in q.seen { slot=0 }
        mask:=len(q.seen)-1
        for &node,i in q.nodes {
            slot:=int(evidence_hash(node.key)&u64(mask))
            for q.seen[slot]!=0 { slot=(slot+1)&mask }
            q.seen[slot]=i+1
        }
    }
    mask:=len(q.seen)-1
    slot:=int(evidence_hash(key)&u64(mask))
    for q.seen[slot]!=0 {
        if q.nodes[q.seen[slot]-1].key==key { return false }
        slot=(slot+1)&mask
    }
    q.seen[slot]=len(q.nodes)+1
    return true
}

Evidence_Search :: struct {
    e:^Memory_Evidence_Index, result:^Memory_Evidence,
    budget:int, limited:bool, closed:bool, async_stop:int,
    phase,total_limit:int, // per-phase allowance and whole-query cap
    reset_sites:^[dynamic]Evidence_Reset_Site,
    ordered:^Memory_Order_Search,
    identity_only:bool, // synchronous alias flow for asynchronous lifetime subjects
    warning_guard:Cleanup_Predicate,
    frames:[dynamic]Evidence_Frame, intern:map[[2]int]int,
    emitted_bindings:map[[2]int]bool,
    // Predicates are translated into query-local call frames. Building a
    // witness never mutates the overview's condition table.
    conditions:Cleanup_Conditions, predicates:map[[2]int]Cleanup_Predicate,
    using queue:Evidence_Queue,
}
evidence_charge :: proc(q:^Evidence_Search) -> bool {
    if q.result.work>=q.budget { q.limited=true; return false }
    q.result.work+=1; return true
}
// Each phase of a witness gets its own work budget. Proving which allocator
// reached an allocation, or reversing a warning to its origin, can explore a
// wide caller graph; it must not leave nothing for following the value.
evidence_next_phase :: proc(q:^Evidence_Search) {
    if q.limited || q.conditions.limited { return }
    q.budget=min(q.result.work+q.phase,q.total_limit); q.conditions.work_limit=q.budget
}
evidence_frame :: proc(q:^Evidence_Search,outer,call:int) -> int {
    if id,ok:=q.intern[{outer,call}]; ok { return id }
    depth:=q.frames[outer].depth+1
    if depth>MEMORY_EVIDENCE_CALL_DEPTH { q.limited=true; return -1 }
    id:=len(q.frames); append(&q.frames,Evidence_Frame{call,outer,depth}); q.intern[{outer,call}]=id
    return id
}
evidence_guard :: proc(q:^Evidence_Search,guard:Cleanup_Predicate,frame:int,depth:=0) -> Cleanup_Predicate {
    if q.ordered!=nil && q.ordered.coarse { return GUARD_TRUE }
    if abs(guard)<=1 { return guard }
    key:=[2]int{int(guard),frame}
    if previous,ok:=q.predicates[key]; ok { return previous }
    if depth>=128 { q.limited=true; return GUARD_UNKNOWN }
    if !evidence_charge(q) { return GUARD_UNKNOWN }
    idx:=q.e.index; n:=cleanup_decision_at(&idx.conditions,guard)
    f:=q.frames[frame]; variable:=GUARD_UNKNOWN
    ordered_id:=0
    if actual,found:=idx.boolean_args[{f.call,n.variable}]; found && frame!=0 {
        variable=evidence_guard(q,actual,f.outer,depth+1)
    } else {
        // Keep the index's variable ordering inside each activation. Reversing
        // it while copying a large switch predicate can expand its diagram.
        ordered_id=frame*(idx.next+1)+n.variable
        variable=cleanup_decision(&q.conditions,ordered_id,GUARD_FALSE,GUARD_TRUE)
    }
    low,high:=GUARD_FALSE,GUARD_FALSE
    if variable!=GUARD_TRUE { low=evidence_guard(q,n.low,frame,depth+1) }
    if variable!=GUARD_FALSE { high=evidence_guard(q,n.high,frame,depth+1) }
    p:=GUARD_UNKNOWN
    if ordered_id!=0 && cleanup_decision_at(&q.conditions,high).variable<ordered_id &&
       cleanup_decision_at(&q.conditions,low).variable<ordered_id {
        p=cleanup_decision(&q.conditions,ordered_id,low,high)
    } else { p=cleanup_choose(&q.conditions,variable,high,low) }
    q.predicates[key]=p
    if q.conditions.limited { q.limited=true }
    return p
}
evidence_site_guard :: proc(q:^Evidence_Search,guard:Cleanup_Predicate,site:Cleanup_Site,frame:int) -> Cleanup_Predicate {
    return cleanup_and(&q.conditions,guard,evidence_guard(q,site.guard,frame))
}
evidence_enqueue :: proc(q:^Evidence_Search,key:Evidence_Key,parent:int,edge:=Evidence_Link{},outer_call:=0,binding_call:=0) {
    key:=key
    if batch:=q.ordered; batch!=nil && !q.identity_only {
        identity:=key; identity.order=0; identity.guard=GUARD_TRUE
        if batch.coarse {
            node,exists:=batch.coarse_ids[identity]
            if !exists {
                node=len(batch.candidates); batch.coarse_ids[identity]=node
                append(&batch.candidates,identity); append(&batch.parent_head,0)
            }
            if parent>=0 {
                append(&batch.parents,Memory_Order_Parent{parent,batch.parent_head[node]})
                batch.parent_head[node]=len(batch.parents)
            }
            return
        } else if !batch.relevant_states[identity] { return }
    }
    if key.guard==GUARD_FALSE || !evidence_insert(&q.queue,key) { return }
    append(&q.nodes,Evidence_Node{key,parent,outer_call,binding_call,edge})
}
evidence_bindings :: proc(q:^Evidence_Search,step:Memory_Evidence_Step,scope:int,until:=max(int)) {
    // Local copies can share a flow node. Only follow the assignments used by
    // this particular argument, return, store or observation.
    since:=0
    if step.kind==.Element {
        for i:=len(q.result.steps)-1;i>=0 && evidence_charge(q);i-=1 {
            s:=q.result.steps[i]
            if s.kind==.Container_Store && s.site.entry==step.site.entry && s.call==scope { since=s.site.order; break }
        }
    }
    chain:=[dynamic]int{}
    for id:=step.site.binding;id!=0 && evidence_charge(q); {
        if q.emitted_bindings[{id,scope}] { break }
        binding:=q.e.index.evidence[id-1].site
        if binding.order<since { break }
        if binding.order<=until { append(&chain,id) }
        id=binding.binding
    }
    for n:=len(chain)-1;n>=0;n-=1 {
        id:=chain[n]; s:=q.e.index.evidence[id-1]; s.call=scope
        q.emitted_bindings[{id,scope}]=true
        evidence_append(q.result,s)
    }
}
evidence_emit :: proc(q:^Evidence_Search,step:Memory_Evidence_Step,binding_call:= -1) {
    if step.site.source.file=="" { return }
    evidence_bindings(q,step,step.call if binding_call<0 else binding_call)
    if step.kind==.Allocation {
        if source,ok:=q.e.index.dependency_allocations[step.site.source]; ok {
            evidence_append(q.result,{.Allocation,source,step.call})
            evidence_append(q.result,{.Result,step.site,step.call})
            return
        }
    }
    evidence_append(q.result,step)
}
evidence_append :: proc(r:^Memory_Evidence,step:Memory_Evidence_Step) {
    if len(r.steps)>0 && r.steps[len(r.steps)-1]==step { return }
    append(&r.steps,step)
}
evidence_route :: proc(q:^Evidence_Search,at:int,backward:bool) {
    if at<0 || at>=len(q.nodes) { return }
    path:=[dynamic]int{}
    for i:=at;i>=0;i=q.nodes[i].parent {
        n:=q.nodes[i]
        if n.parent<0 { break }
        if evidence_has_site(n.edge) { append(&path,i) }
    }
    if backward { for i in path { n:=&q.nodes[i]; evidence_emit(q,evidence_link_step(n.edge),n.binding_call) } }
    else { for i:=len(path)-1;i>=0;i-=1 { n:=&q.nodes[path[i]]; evidence_emit(q,evidence_link_step(n.edge),n.binding_call) } }
}

evidence_in_entry :: proc(q:^Evidence_Search,n:Evidence_Key,entry:int) -> bool {
    if n.entry>=0 { return entry==n.entry }
    return n.frame!=0 && q.e.targets[{q.frames[n.frame].call,entry}]
}
evidence_in_order :: proc(n:Evidence_Key,site:Cleanup_Site,backward:bool) -> bool {
    return n.order==0 || (site.order<=n.order if backward else site.order>=n.order)
}

// Traverse the existing layered value graph. A callback's untagged transfer
// is a delivery into a fresh invocation, never a synchronous return.
evidence_expand :: proc(q:^Evidence_Search,at:int,backward:bool) {
    evidence_expand_key(q,at,backward,q.nodes[at].key)
}
evidence_expand_key :: proc(q:^Evidence_Search,at:int,backward:bool,n:Evidence_Key) {
    idx:=q.e.index
    value,layer:=cleanup_fact_value(n.fact),n.fact%CLEANUP_LAYERS
    edges:=cleanup_edges(idx.backward,value) if backward else cleanup_edges(idx.forward,value)
    batches:=[2][]Cleanup_Arc{edges.arcs,nil}
    if batch:=q.ordered; batch!=nil && !q.identity_only {
        edges.shift=nil // ordered arcs are already in this generation
        if n.frame==0 { batches[0]=batch.edges[value][:] }
        else {
            batches[0]=batch.local_edges[value][:]
            batches[1]=batch.return_edges[{value,q.frames[n.frame].call}][:]
        }
    }
    for batch in batches { for arc in batch {
        edge:=cleanup_bound(edges,arc)
        if !evidence_charge(q) { break }
        if q.identity_only && (edge.kind!=.Flow || q.e.modes[abs(edge.call)]!=.Call ||
           edge.evidence!=0 && idx.evidence[edge.evidence-1].kind==.Callback) { continue }
        key:=n; step:=Evidence_Link{}; direction:=edge.call
        if q.ordered!=nil && !q.ordered.coarse {
            pair:=[2]int{edge.to,value} if backward else [2]int{value,edge.to}
            if receiver,ok:=idx.receiver_edges[pair]; ok {
                choices:=memory_order_receiver(q,receiver.base,n.frame,receiver.object,0)
                key.guard=cleanup_and(&q.conditions,key.guard,memory_order_receiver_choice(q,choices,receiver.other))
                if key.guard==GUARD_FALSE { continue }
            }
            if first,ok:=idx.order_exit_guards[pair]; ok {
                guard:=evidence_guard(q,first,key.frame)
                others:=idx.other_exit_guards[pair]
                for p in others { guard=cleanup_or(&q.conditions,guard,evidence_guard(q,p,key.frame)) }
                key.guard=cleanup_and(&q.conditions,key.guard,guard)
                if key.guard==GUARD_FALSE { continue }
            }
            if guard,ok:=idx.order_guards[pair]; ok {
                key.guard=cleanup_and(&q.conditions,key.guard,evidence_guard(q,guard,key.frame))
                if key.guard==GUARD_FALSE { continue }
            }
        }
        if edge.evidence!=0 {
            stored:=&idx.evidence[edge.evidence-1]
            step={stored.kind,&stored.site,stored.call}
            if step.kind==.Callback { direction= -step.call if backward else step.call }
        }
        if direction!=0 {
            call:=abs(direction); site:=idx.call_sites[call]
            if q.e.modes[call]!=.Call && (direction<0)!=backward { q.async_stop=at+1; continue }
            outer_call:=0; binding_call:=q.frames[key.frame].call
            if edge.evidence==0 {
                kind:=Memory_Evidence_Kind.Argument if (direction>0)!=backward else .Result
                if kind==.Result {
                    source:=edge.to if backward else value
                    if source not_in idx.results { kind=.Call_Write }
                }
                if kind==.Argument {
                    switch q.e.modes[call] { case .Thread: kind=.Thread; case .Callback: kind=.Callback; case .Call: }
                }
                step={kind,&idx.call_sites[call],call}
            }
            if direction>0 {
                // In reverse, entering a callee follows a returned value.
                if !evidence_in_entry(q,key,site.entry) || !evidence_in_order(key,site,backward) { continue }
                key.guard=evidence_site_guard(q,key.guard,site,key.frame)
                if test,ok:=idx.callable_guards[{call,edge.to}]; ok { key.guard=cleanup_and(&q.conditions,key.guard,evidence_guard(q,test,key.frame)) }
                key.frame=evidence_frame(q,key.frame,call)
                if key.frame<0 { return }
                key.entry= -1; key.order=0
            } else {
                if key.frame!=0 {
                    frame:=q.frames[key.frame]; if frame.call!=call { continue }
                    key.frame=frame.outer
                } else if q.closed {
                    if q.ordered!=nil && (key.entry<0 || q.e.targets[{call,key.entry}]) { q.ordered.outward[call]=true }
                    continue
                }
                else { outer_call=call }
                if key.entry>=0 && !q.e.targets[{call,key.entry}] { continue }
                if test,ok:=idx.callable_guards[{call,value}]; ok { key.guard=cleanup_and(&q.conditions,key.guard,evidence_guard(q,test,key.frame)) }
                key.entry=site.entry; key.order=site.order
                binding_call=q.frames[key.frame].call
                key.guard=evidence_site_guard(q,key.guard,site,key.frame)
            }
            key.fact=cleanup_fact(edge.to,layer); evidence_enqueue(q,key,at,step,outer_call,binding_call)
        } else {
            if edge.evidence!=0 {
                if !evidence_in_entry(q,key,step.site.entry) || !evidence_in_order(key,step.site^,backward) { continue }
                key.entry=step.site.entry; key.order=step.site.order
                key.guard=evidence_site_guard(q,key.guard,step.site^,key.frame)
                step.call=q.frames[key.frame].call
            }
            layers,count:=cleanup_layers_after(edge.kind,layer,backward)
            for k in 0..<count { key.fact=cleanup_fact(edge.to,layers[k]); evidence_enqueue(q,key,at,step,binding_call=q.frames[key.frame].call) }
        }
    } }
}

Evidence_Hit :: struct {
    node:int, step:Memory_Evidence_Step, stop:Memory_Evidence_Stop, allocation:int,
    warning_frame:int,
    release:int, // one-based index for a witnessed release
    stop_reason:string,
}
evidence_start :: proc(q:^Evidence_Search,value,layer,entry,order,frame:int,guard:Cleanup_Predicate) {
    evidence_clear(&q.queue)
    evidence_enqueue(q,{cleanup_fact(value,layer),frame,entry,order,guard},-1)
}

// Reverse a concrete warning observation to an allocation, or the allocation's
// allocator input to the seeds of its selected overview group.
evidence_origin :: proc(q:^Evidence_Search,allocator:bool) -> (Evidence_Hit,bool) {
    idx:=q.e.index; closest:=0; reason:=Memory_Evidence_Stop.Unknown_Origin
    for head:=0;head<len(q.nodes) && !q.limited;head+=1 {
        n:=q.nodes[head]; value:=cleanup_fact_value(n.fact)
        if allocator {
            if q.e.seeds[{q.result.allocator,n.fact}] { return {node=head},true }
        } else if n.fact%CLEANUP_LAYERS==1 {
            items:=q.e.observations[value]
            for ob in items {
                if !evidence_charge(q) { break }
                if ob.kind!=.Allocation { continue }
                if q.result.allocator>=0 && !q.e.memberships[{q.result.allocator,ob.index}] { continue }
                a:=idx.allocations[ob.index]
                if !evidence_in_entry(q,n.key,a.site.entry) || !evidence_in_order(n.key,a.site,true) { continue }
                // A backward search can discover a caller after crossing a
                // guarded use. Replay with its actual Boolean arguments before
                // accepting the origin. An infeasible caller does not close
                // the search for a different caller.
                if !q.closed {
                    root,frame:=head,0
                    for q.nodes[root].parent>=0 {
                        if !evidence_charge(q) { break }
                        if call:=q.nodes[root].outer_call; call!=0 {
                            frame=evidence_frame(q,frame,call)
                            if frame<0 { break }
                        }
                        root=q.nodes[root].parent
                    }
                    if q.limited { break }
                    if frame!=0 {
                        seed:=q.nodes[root].key
                        active:=evidence_guard(q,q.warning_guard,frame)
                        if active==GUARD_FALSE { continue }
                        nodes,seen:=q.nodes,q.seen
                        q.nodes=nil; q.seen=nil; q.closed=true
                        seed.frame=frame; seed.guard=active; evidence_enqueue(q,seed,-1)
                        hit,ok:=evidence_origin(q,false)
                        q.closed=false
                        if ok { hit.warning_frame=frame; return hit,true }
                        q.nodes=nodes; q.seen=seen
                        continue
                    }
                }
                guard:=evidence_site_guard(q,n.guard,a.site,n.frame)
                if guard==GUARD_FALSE { continue }
                if q.result.allocator>=0 && !evidence_warning_allocator(q,a,n.frame,guard) { continue }
                return {node=head,allocation=ob.index,step={.Allocation,a.site,q.frames[n.frame].call}},true
            }
        }
        if idx.fallback[value] || !allocator && idx.shared[value] {
            closest=head; reason=.Shared_Storage; continue
        }
        if reason!=.Shared_Storage && evidence_has_site(n.edge) { closest=head }
        evidence_expand(q,head,true)
    }
    return {node=closest,stop=reason},false
}

// Group membership alone is insufficient when one site is invoked with two
// allocators. Check the allocator at the invocation reached from the warning.
evidence_warning_allocator :: proc(q:^Evidence_Search,a:Cleanup_Allocation,frame:int,guard:Cleanup_Predicate) -> bool {
    nodes,seen,closed,async_stop:=q.nodes,q.seen,q.closed,q.async_stop
    q.nodes=nil; q.seen=nil; q.closed=false; q.async_stop=0
    defer { q.nodes=nodes; q.seen=seen; q.closed=closed; q.async_stop=async_stop }
    evidence_start(q,a.arena,0,a.site.entry,a.site.order,frame,guard)
    hit,ok:=evidence_origin(q,true)
    if ok {
        group:=q.e.overview.allocators[q.result.allocator]
        if group.has_site { evidence_emit(q,{.Allocator,group.site,0}) }
        evidence_route(q,hit.node,true)
    }
    return ok
}

evidence_outcome :: proc(q:^Evidence_Search,x:Memory_Outcome,receiver_frame:int,reset:Cleanup_Site,other_branch:=false) -> Evidence_Hit {
    idx:=q.e.index; last:=Evidence_Hit{node=0,stop=.Unknown_Continuation}
    last_order:= -1; reached_receiver:=false; shared:= -1
    stored:Evidence_Hit
    for head:=0;head<len(q.nodes) && !q.limited;head+=1 {
        n:=q.nodes[head]; value:=cleanup_fact_value(n.fact); layer:=n.fact%CLEANUP_LAYERS
        receiver:=n.frame==receiver_frame && (x.call==0 || n.entry==idx.call_sites[x.call].entry)
        if receiver && (x.call==0 || n.edge.kind==.Result && n.edge.call==x.call) {
            reached_receiver=true
            if x.result=="_" && idx.discarded_results[value]==x.call {
                return {node=head,stop=.No_Release_Observed}
            }
            if last_order<0 { last.node=head }
        }
        if last_order<0 && last.stop!=.Shared_Storage && evidence_has_site(n.edge) &&
           (!reached_receiver || x.call==0 || receiver) { last.node=head }
        if x.fate==.Released && idx.uncertain_receiver[value] {
            shared=head; last={node=head,stop=.Shared_Storage,stop_reason="Ambiguous receiver · the release may target another object"}; continue
        }
        items:=q.e.observations[value]
        for ob in items {
            if !evidence_charge(q) { break }
            site:Cleanup_Site; kind:=Memory_Evidence_Kind.Use; stop:=Memory_Evidence_Stop.Complete
            switch ob.kind {
            case .Allocation: continue
            case .Removal:
                if !receiver || x.fate!=.Unreleased && !other_branch { continue }
                site=idx.container_removals[ob.index].site; kind=.Container_Remove
            case .Binding:
                if !receiver || x.fate!=.Unreleased && x.fate!=.Temp && x.fate!=.Arena && !other_branch { continue }
                site=idx.evidence[ob.index-1].site; kind=.Assignment
            case .Release:
                if layer!=1 || x.allocator<0 { continue }
                r:=idx.releases[ob.index]; if r.through!=0 { continue } // seek the actual operation inside the callee
                if r.displacement==.Interior && x.fate==.Unreleased {
                    // The call executed, even though its address cannot retire
                    // the base. Keep that source available on the drop path.
                    site=r.site; kind=.Release_Attempt; stop=.No_Release_Observed
                    break
                }
                if x.fate!=.Released && x.fate!=.Possibly_Released { continue }
                effect,known:=q.e.overview.allocators[x.allocator].effects[ob.index]
                if !known || effect==.Mismatch || effect==.Rejected { continue }
                if effect==.Possible && x.fate==.Released { continue }
                site=r.site; site.guard=r.guard; kind=.Release_Attempt if effect==.Possible else .Release
            case .Store:
                if x.fate!=.Stored && !other_branch { continue }
                site=idx.stores[ob.index].site; kind=.Field_Store
            case .Read:
                r:=idx.reads[ob.index]
                row:=idx.boundary_handoffs[ob.index]
                if x.boundary!=0 && row!=x.boundary { continue }
                if (other_branch || x.fate==.Transferred || x.fate==.Handed_Off) && row>0 && idx.boundaries[row-1].kind==.Transfer {
                    site=idx.boundaries[row-1].site; kind=.Ownership_Transfer
                } else if (other_branch || x.fate==.Handed_Off) && r.unknown {
                    site=idx.opaque_sites[ob.index]; if site.source.file=="" { site=r.site }
                    kind=.Opaque_Call; stop=.Opaque_Call
                } else if receiver && (other_branch || x.fate==.Unreleased || x.fate==.Temp || x.fate==.Arena) {
                    site=r.site
                } else { continue }
            }
            if reset.source.file!="" && site.entry==reset.entry && site.order>=reset.order { continue }
            if !evidence_in_entry(q,n.key,site.entry) || !evidence_in_order(n.key,site,false) { continue }
            if evidence_site_guard(q,n.guard,site,n.frame)==GUARD_FALSE { continue }
            hit:=Evidence_Hit{node=head,step={kind,site,q.frames[n.frame].call},stop=stop}
            if kind==.Opaque_Call { hit.stop_reason=idx.opaque_reasons[ob.index] }
            if ob.kind==.Release { hit.release=ob.index+1 }
            if other_branch && kind==.Field_Store {
                if stored.step.site.source.file=="" { stored=hit }
                continue // a later release can retire the stored value
            }
            if kind!=.Use && kind!=.Assignment && kind!=.Container_Remove && stop!=.No_Release_Observed { return hit }
            if site.order>last_order { last=hit; last_order=site.order }
        }
        if x.boundary==0 && (other_branch || x.fate==.Handed_Off) && value in idx.results && n.edge.kind==.Return {
            edges:=cleanup_edges(idx.forward,value); has_receiver:=false
            for arc in edges.arcs { edge:=cleanup_bound(edges,arc); if !evidence_charge(q) { break }; if edge.call<0 { has_receiver=true; break } }
            if !has_receiver && !q.limited { return {node=head,stop=.External_Result} }
            if other_branch && q.closed && n.frame==0 { return {node=head,stop=.Unknown_Continuation} }
        }
        if idx.shared[value] || idx.fallback[value] {
            shared=head
            if last_order<0 { last={node=head,stop=.Shared_Storage} }
            continue
        }
        evidence_expand(q,head,false)
    }
    if other_branch && stored.step.site.source.file!="" { return stored }
    if (other_branch || x.fate==.Unreleased) && shared>=0 { return {node=shared,stop=.Shared_Storage} }
    if q.async_stop!=0 && (last_order<0 || x.fate==.Unreleased || other_branch) { return {node=q.async_stop-1,stop=.Async_Order} }
    if !q.limited && last.stop!=.Shared_Storage {
        // For an explicit blank only the matching returned slot above proves
        // the drop. A different result or a last local use cannot stand in.
        if x.fate==.Unreleased && x.result=="_" { last.stop=.Unknown_Continuation }
        else if (other_branch || x.fate==.Unreleased) && (reached_receiver || x.call==0) { last.stop=.No_Release_Observed }
        if x.fate==.Temp || x.fate==.Arena { last.stop=.Allocator_Managed }
    }
    return last
}

// Consider only allocator values on the selected allocator witness. Compare a
// caller's reset to the exact call that created the allocation in that frame.
Evidence_Reset_Site :: struct { site:Cleanup_Site, possible:bool }
Evidence_Reset :: struct { boundary,operation:Memory_Evidence_Step, guard:Cleanup_Predicate, caller,reset:int, conditional:bool }
evidence_reset :: proc(q:^Evidence_Search,at,frame:int,a:Cleanup_Allocation) -> Evidence_Reset {
    idx:=q.e.index
    reset_clock:=bench_now(); defer bench_end(.lifetime_resets,reset_clock)
    best:=Evidence_Reset{}; best_depth:= -1
    for i:=at;i>=0;i=q.nodes[i].parent {
        n:=q.nodes[i]; if n.fact%CLEANUP_LAYERS!=0 { continue }
        created:=a.site; current:=frame
        for current!=n.frame && current!=0 {
            f:=q.frames[current]; created=idx.call_sites[f.call]; current=f.outer
        }
        if current!=n.frame { continue }
        candidates:=q.e.resets[allocator_storage(q.e.index,cleanup_fact_value(n.fact))]
        for candidate in candidates {
            if !evidence_charge(q) { return {} }
            reset:=idx.resets[candidate.index]; s:=reset.site
            if candidate.call!=0 { s=idx.call_sites[candidate.call]; s.guard=candidate.guard }
            if s.entry!=created.entry || !memory_runs_after(idx,created,s) || reset.scoped && created.order<=reset.since { continue }
            if reset.default_temp_only && q.e.overview.allocators[q.result.allocator].kind!=.Temp { continue }
            origin_guard:=q.nodes[at].guard
            reset_guard:=evidence_guard(q,s.guard,current)
            active:=cleanup_and(&q.conditions,origin_guard,reset_guard)
            if active==GUARD_FALSE { continue }
            // A guard shared with the allocation does not make cleanup conditional
            // once this allocation exists. Call projections include the actual arguments.
            conditional:=cleanup_and(&q.conditions,origin_guard,-reset_guard)!=GUARD_FALSE
            if q.reset_sites!=nil {
                // The procedure timeline has already entered the branch containing
                // this statement. Only a guard inside its operation can still skip it.
                conditional_at_site:=reset.conditional_guard
                if candidate.call!=0 { conditional_at_site=conditional_at_site || candidate.guard!=idx.call_sites[candidate.call].guard }
                append(q.reset_sites,Evidence_Reset_Site{s,conditional_at_site})
            }
            depth:=q.frames[current].depth
            if depth>best_depth || depth==best_depth && s.order<best.boundary.site.order {
                caller:=q.frames[current].call
                best={boundary={.Reset,s,caller},operation={.Reset,reset.site,caller},guard=active,caller=caller,
                      reset=candidate.index+1,conditional=conditional}
                if candidate.call!=0 {
                    best.boundary={.Argument,s,candidate.call}; best.operation.call=candidate.call
                }
                best_depth=depth
            }
        }
    }
    return best
}

// Work back from the actual release, including conditions on calls that
// carried the value. Keep the earliest arm that can flip while this allocation
// and allocator still exist. Predicate IDs below belong to this query only.
evidence_release_reasons :: proc(q:^Evidence_Search,hit:Evidence_Hit,origin:Cleanup_Predicate) -> (branch:Memory_Branch_Witness,opposite:Cleanup_Predicate) {
    if hit.release==0 { return }
    idx:=q.e.index; r:=q.result
    if idx.releases[hit.release-1].displacement==.Unknown { r.release_reasons+={.Address} }
    if hit.step.kind==.Release_Attempt { evidence_allocator_reason(q,hit.release-1) }
    witness:=evidence_site_guard(q,q.nodes[hit.node].guard,hit.step.site,q.nodes[hit.node].frame)
    release_test:=evidence_guard(q,hit.step.site.guard,q.nodes[hit.node].frame)
    if cleanup_and(&q.conditions,origin,-release_test)!=GUARD_FALSE { r.release_reasons+={.Conditional} }
    site:=hit.step.site; frame:=q.nodes[hit.node].frame
    for at:=hit.node;at>=0 && evidence_charge(q);at=q.nodes[at].parent {
        n:=q.nodes[at]
        if idx.uncertain_receiver[cleanup_fact_value(n.fact)] { r.release_reasons+={.Object_Identity} }
        // A ternary is an edge predicate, outside the statement path tree.
        // The edge guard is the selected arm, including negated conditions.
        if n.edge.kind==.Condition && n.parent>=0 && evidence_has_site(n.edge) && idx.selections[cleanup_fact_value(n.fact)]==.Expression {
            if choice,ok:=idx.loop_choices[cleanup_fact_value(n.fact)]; ok && choice.value[0]!=choice.value[1] {
                arm:=evidence_link_site(n.edge)
                test:=evidence_guard(q,arm.guard,n.frame)
                other:=cleanup_and(&q.conditions,origin,-test)
                if abs(test)>1 && other!=GUARD_FALSE && other!=GUARD_UNKNOWN && cleanup_and(&q.conditions,witness,-test)==GUARD_FALSE {
                    branch={arm,choice.value[0]==cleanup_fact_value(q.nodes[n.parent].fact)}
                    opposite=other
                }
            }
        }
        first_order:=max(int)
        for p:=site.path;p>0 && evidence_charge(q);p=idx.paths[p].parent {
            arm:=idx.paths[p]
            condition,ok:=idx.type_memory.conditions[p]
            if !ok || abs(arm.test)<=1 { continue }
            test:=evidence_guard(q,arm.test,frame)
            if abs(test)<=1 || cleanup_and(&q.conditions,witness,-test)!=GUARD_FALSE { continue }
            other:=cleanup_and(&q.conditions,origin,-test)
            if other==GUARD_FALSE || other==GUARD_UNKNOWN { continue }
            branch={condition,arm.arm==1}; opposite=other; first_order=condition.order
        }
        // A release after "if keep { return }" is lexically outside the
        // branch. The indexed return and the surviving predicate establish
        // which arm reached it.
        returning,has_returns:=q.e.returning_arms[site.entry]
        if has_returns && site.source.file!="" && !site.deferred {
            for p in returning {
                if !evidence_charge(q) { break }
                arm:=idx.paths[p]; condition:=idx.type_memory.conditions[p]
                if condition.order>=min(site.order,first_order) || arm.iteration!=idx.paths[site.path].iteration { continue }
                parent:=site.path
                for parent>0 && parent!=arm.parent && evidence_charge(q) { parent=idx.paths[parent].parent }
                if parent!=arm.parent { continue }
                test:=evidence_guard(q,arm.test,frame)
                if abs(test)<=1 || cleanup_and(&q.conditions,witness,test)!=GUARD_FALSE { continue }
                other:=cleanup_and(&q.conditions,origin,test)
                if other==GUARD_FALSE || other==GUARD_UNKNOWN { continue }
                branch={condition,arm.arm!=1}; opposite=other; first_order=condition.order
            }
        }
        site=evidence_link_site(n.edge); frame=n.frame
        if n.parent>=0 && q.frames[q.nodes[n.parent].frame].depth<q.frames[frame].depth { frame=q.nodes[n.parent].frame }
    }
    if branch.site.source.file!="" { r.release_reasons+={.Conditional}; r.release_condition=branch }
    return
}

evidence_allocator_reason :: proc(q:^Evidence_Search,release:int) {
    r:=q.result; r.release_reasons+={.Allocator}
    o:=q.e.overview
    if r.allocator>=0 && o.allocators[r.allocator].free_mode==.Order_Dependent { r.release_reasons+={.Allocation_Order} }
    if release>=0 && release<len(o.release_routes) {
        #partial switch o.release_routes[release] {
        case .Possibly_Forgotten: r.release_reasons+={.Tracker_Record}
        case .Resize_Uncertain: r.release_reasons+={.Resize_Route}
        }
    }
}

evidence_for_outcome :: proc(q:^Evidence_Search,ai,oi:int,other_branch:=false) {
    idx:=q.e.index; o:=q.e.overview; r:=q.result
    if ai<0 || ai>=len(o.allocations) || oi<0 || oi>=len(o.allocations[ai].outcomes) { return }
    a:=idx.allocations[ai]; x:=o.allocations[ai].outcomes[oi]
    if other_branch && x.fate!=.Possibly_Released { return }
    r.allocation=ai; r.allocator=x.allocator; r.call=x.call; r.fate=x.fate; r.outcome_record=oi+1
    r.possible=r.possible || x.fate==.Possibly_Released || memory_local_field_drop(x) ||
               loop_optional_site(idx,a.site) || x.replacement!=0 && o.allocations[ai].fate==.Mixed
    if x.boundary>0 { r.possible=r.possible || idx.boundaries[x.boundary-1].guard!=GUARD_TRUE }
    if x.limited {
        evidence_emit(q,{.Allocation,a.site,0}); r.stop=.Search_Limit; return
    }
    r.stop=.Unknown_Origin
    calls:=[dynamic]int{}
    for p:=x.path;p!=nil;p=p.outer {
        if !evidence_charge(q) || len(calls)>=MEMORY_EVIDENCE_CALL_DEPTH { q.limited=true; break }
        append(&calls,p.call)
    }
    frame:=0
    for i:=len(calls)-1;i>=0;i-=1 { frame=evidence_frame(q,frame,calls[i]) }
    receiver_frame:=0
    guard:=evidence_guard(q,a.site.guard,frame)
    reset:=Evidence_Reset{}
    if x.allocator>=0 && !q.limited {
        origin_clock:=bench_now()
        defer { bench_end(.lifetime_origins,origin_clock); bench_add(.lifetime_origin_work,r.work); bench_add(.lifetime_origin_nodes,len(q.nodes)) }
        evidence_start(q,a.arena,0,a.site.entry,a.site.order,frame,guard)
        hit,ok:=evidence_origin(q,true)
        // The allocator may be inherited from above the call that distinguishes
        // the outcome. Bind those outer invocations before following the value.
        if ok {
            for i:=hit.node;i>=0;i=q.nodes[i].parent {
                if call:=q.nodes[i].outer_call; call!=0 {
                    receiver_frame=evidence_frame(q,receiver_frame,call)
                    if receiver_frame<0 { break }
                }
            }
            if receiver_frame>0 && !q.limited {
                frame=receiver_frame
                for i:=len(calls)-1;i>=0;i-=1 { frame=evidence_frame(q,frame,calls[i]); if frame<0 { break } }
                if frame<0 { evidence_emit(q,{.Allocation,a.site,x.call}); return }
                q.closed=true; guard=evidence_guard(q,a.site.guard,frame)
                evidence_start(q,a.arena,0,a.site.entry,a.site.order,frame,guard)
                hit,ok=evidence_origin(q,true)
            }
        }
        if ok {
            group:=o.allocators[x.allocator]
            if group.has_site { evidence_emit(q,{.Allocator,group.site,0}) }
            guard=q.nodes[hit.node].guard
            evidence_route(q,hit.node,true)
            if x.fate==.Temp || x.fate==.Arena || q.reset_sites!=nil {
                candidates:=evidence_reset(q,hit.node,frame,a)
                if x.fate==.Temp || x.fate==.Arena { reset=candidates }
                if reset.boundary.site.source.file!="" { guard=reset.guard }
            }
        } else {
            if len(q.nodes)>0 { evidence_route(q,hit.node,true) }
            evidence_emit(q,{.Allocation,a.site,q.frames[frame].call})
            r.stop=hit.stop; return
        }
    }
    if frame!=0 && q.e.modes[q.frames[frame].call]!=.Call {
        call:=q.frames[frame].call
        evidence_emit(q,{.Callback if q.e.modes[call]==.Callback else .Thread,idx.call_sites[call],call})
    }
    evidence_emit(q,{.Allocation,a.site,q.frames[frame].call})
    if q.limited || x.fate==.Unresolved {
        if x.allocator>=0 { r.stop=.Unknown_Continuation }
        return
    }
    evidence_next_phase(q)
    evidence_start(q,a.value,1,a.site.entry,a.site.order,frame,guard)
    q.closed=x.call!=0 || receiver_frame!=0; q.async_stop=0
    if x.result=="_" {
        for cursor:=frame;cursor>0;cursor=q.frames[cursor].outer {
            if q.frames[cursor].call==x.call { receiver_frame=q.frames[cursor].outer; break }
        }
    }
    path_clock:=bench_now()
    hit:=evidence_outcome(q,x,receiver_frame,reset.boundary.site)
    bench_end(.lifetime_paths,path_clock); bench_add(.lifetime_path_nodes,len(q.nodes))
    if x.fate==.Possibly_Released && !q.limited {
        origin:=guard
        for f:=frame;f>0 && evidence_charge(q);f=q.frames[f].outer {
            call:=q.frames[f]
            origin=evidence_site_guard(q,origin,idx.call_sites[call.call],call.outer)
        }
        branch,other:=evidence_release_reasons(q,hit,origin)
        r.branch=branch
        if hit.stop==.Shared_Storage { r.release_reasons+={.Object_Identity} }
        if other_branch {
            if branch.site.source.file=="" || q.limited { r.stop=.Unknown_Continuation; return }
            r.branch.taken=!branch.taken; r.release_reasons={}; r.release_condition={}; r.fate=.Unresolved
            evidence_start(q,a.value,1,a.site.entry,a.site.order,frame,other)
            q.closed=true; q.async_stop=0
            hit=evidence_outcome(q,x,receiver_frame,{},other_branch=true)
            if !q.limited {
                #partial switch hit.step.kind {
                case .Release,.Release_Attempt:
                    _,_=evidence_release_reasons(q,hit,other)
                    r.fate=.Released if r.release_reasons=={} else .Possibly_Released
                case .Field_Store: r.fate=.Stored
                case .Ownership_Transfer: r.fate=.Transferred
                case .Opaque_Call: r.fate=.Handed_Off
                }
                if hit.stop==.No_Release_Observed { r.fate=.Unreleased }
                if hit.stop==.External_Result { r.fate=.Handed_Off }
            }
        }
    } else if other_branch { r.stop=.Invalid_Selection; return }
    for at:=hit.node;at>=0;at=q.nodes[at].parent {
        if row:=idx.ownership_witness[cleanup_fact_value(q.nodes[at].fact)]; row!=0 { r.ownership=row; break }
    }
    evidence_route(q,hit.node,false)
    if step:=idx.countdown_steps[hit.step.call]; step!=0 && hit.step.kind==.Release {
        evidence_emit(q,{.Argument,idx.call_sites[step],step})
    }
    if hit.step.site.source.file!="" { evidence_emit(q,hit.step) }
    r.stop=hit.stop; r.stop_reason=hit.stop_reason
    if q.limited { return }
    if hit.stop==.No_Release_Observed {
        // A drop is an inference at the last supported binding/use. There
        // need not be an executable statement where the reference disappears.
        last:=r.steps[len(r.steps)-1]; last.kind=.Drop
        if x.replacement!=0 { last.site=idx.loop_replacements[x.replacement-1].site }
        evidence_append(r,last)
    } else if hit.stop==.Allocator_Managed {
        if reset.boundary.site.source.file!="" {
            if reset.boundary.kind==.Argument { evidence_emit(q,reset.boundary,reset.caller) }
            evidence_emit(q,reset.operation); r.possible=r.possible || reset.conditional; r.stop=.Complete
            r.lifetime={.Conditional if reset.conditional else .Traced,reset.reset,.Complete}
        } else if memory_index_incomplete(idx) || o.limited { r.stop=.Search_Limit; r.stop_reason="Reset discovery incomplete" }
        else { last:=r.steps[len(r.steps)-1]; last.kind=.Allocator_Lifetime; evidence_append(r,last) }
    }
}

evidence_release_route :: proc(q:^Evidence_Search,ri,warning_frame:int,guard:Cleanup_Predicate,endpoint:=Memory_Evidence_Kind.Release,show_conditions:=false) -> bool {
    idx:=q.e.index; index:=ri; frame:=warning_frame; active:=guard
    for !q.limited {
        release:=idx.releases[index]; site:=release.site; site.guard=release.guard
        if show_conditions { evidence_field_conditions(q,site) }
        if release.through==0 { evidence_emit(q,{endpoint,site,q.frames[frame].call}); return true }
        found:=false
        sources:=idx.release_sources[index]
        for origin in sources {
            if !evidence_charge(q) { return false }
            call,next:=origin[0],origin[1]
            child:=evidence_frame(q,frame,call); if child<0 { return false }
            test:=evidence_guard(q,idx.releases[next].guard,child)
            allowed:=cleanup_and(&q.conditions,active,test); if allowed==GUARD_FALSE { continue }
            step:=Memory_Evidence_Step{.Argument,site,call}
            edges:=cleanup_edges(idx.forward,release.value)
            for arc in edges.arcs {
                edge:=cleanup_bound(edges,arc)
                if !evidence_charge(q) { return false }
                if edge.call==call && edge.to==idx.releases[next].value && edge.evidence!=0 {
                    step.site.binding=idx.evidence[edge.evidence-1].site.binding; break
                }
            }
            evidence_emit(q,step,q.frames[frame].call)
            active=allowed; frame=child; index=next; found=true; break
        }
        if !found {
            evidence_emit(q,{.Argument,site,q.frames[frame].call}); q.result.stop=.Unknown_Continuation; return false
        }
    }
    return false
}

// A warning can select an allocation whose other invocations have entirely
// different fates. Retain only metadata common to the compatible outcomes.
evidence_warning_metadata :: proc(q:^Evidence_Search,frame:int) {
    r:=q.result; allocator:=r.allocator; fate:=Memory_Fate.Unresolved; found:=false
    outcomes:=q.e.overview.allocations[r.allocation].outcomes
    for x in outcomes {
        if !evidence_charge(q) { return }
        if r.allocator>=0 && x.allocator!=r.allocator { continue }
        current:=frame; compatible:=true
        for p:=x.path;p!=nil && current!=0;p=p.outer {
            if !evidence_charge(q) { return }
            if q.frames[current].call!=p.call { compatible=false; break }
            current=q.frames[current].outer
        }
        if !compatible { continue }
        if !found { allocator=x.allocator; fate=x.fate; found=true }
        else {
            if allocator!=x.allocator { allocator= -1 }
            if fate!=x.fate { fate=.Mixed }
        }
    }
    if found { r.allocator=allocator; r.fate=fate }
}

evidence_to_site :: proc(q:^Evidence_Search,value:int,site:Cleanup_Site,contained:bool) -> int {
    r:=q.result
    if value!=0 {
        guard:=evidence_guard(q,q.warning_guard,0)
        evidence_start(q,value,1,site.entry,site.order,0,guard)
        if contained {
            for layer in 2..<CLEANUP_VALUE_LAYERS { evidence_enqueue(q,{cleanup_fact(value,layer),0,site.entry,site.order,guard},-1) }
        }
    }
    warning_frame:=0
    if len(q.nodes)>0 {
        hit,ok:=evidence_origin(q,false)
        if ok {
            r.allocation=hit.allocation; r.call=hit.step.call; evidence_emit(q,hit.step)
            warning_frame=hit.warning_frame
            if warning_frame!=0 { r.call=q.frames[warning_frame].call }
            evidence_warning_metadata(q,q.nodes[hit.node].frame)
            r.stop=.Complete
        } else { r.stop=hit.stop }
        evidence_route(q,hit.node,true)
    }
    return warning_frame
}

// The reverse witness may include a different route through local copies.
// The allocation and the sequence of call boundaries must still match exactly.
evidence_passes_store :: proc(q:^Evidence_Search,prefix,path:[]Memory_Evidence_Step,anchor:Memory_Evidence_Step) -> bool {
    boundary :: bit_set[Memory_Evidence_Kind]{.Argument,.Result,.Call_Write,.Callback,.Thread,.Return}
    // A reverse walk starting inside the owner's procedure can leave its
    // outer caller unbound. The allocator witness may establish that frame.
    agrees :: proc(known,step:Memory_Evidence_Step) -> bool {
        return known.site==step.site && known.kind==step.kind && (known.call==0 || known.call==step.call)
    }
    at:=0
    for at<len(prefix) && prefix[at].kind!=.Allocation { if !evidence_charge(q) { return false }; at+=1 }
    started:=false
    for step in path {
        if !evidence_charge(q) { return false }
        if !started {
            if step.kind!=.Allocation { continue }
            if at>=len(prefix) || !agrees(prefix[at],step) { return false }
            started=true; at+=1; continue
        }
        for at<len(prefix) && (prefix[at].kind not_in boundary) { if !evidence_charge(q) { return false }; at+=1 }
        if step.kind in boundary {
            if at>=len(prefix) || !agrees(prefix[at],step) { return false }
            at+=1
        } else if at==len(prefix) && step.site.source==anchor.site.source && step.site.label==anchor.site.label &&
                  step.site.entry==anchor.site.entry && step.site.guard==anchor.site.guard &&
                  step.site.path==anchor.site.path && step.site.defer_run==anchor.site.defer_run &&
                  (anchor.call==0 || step.call==anchor.call) && (step.kind==.Field_Store || step.kind==.Container_Store) { return true }
    }
    return false
}

// Reverse from the particular store. Extend through an allocation outcome only
// when its witness goes through that store with the same prefix of call transfers.
evidence_for_store :: proc(q:^Evidence_Search,si,allocator:int) {
    idx:=q.e.index; r:=q.result
    if si<0 || si>=len(idx.stores) || allocator< -1 || allocator>=len(q.e.overview.allocators) { return }
    store:=idx.stores[si]; r.allocator=allocator; r.stop=.Unknown_Origin; q.warning_guard=store.site.guard
    frame:=evidence_to_site(q,store.value,store.site,true)
    anchor:=Memory_Evidence_Step{.Field_Store,store.site,q.frames[frame].call}
    evidence_emit(q,anchor)
    if r.allocation<0 || q.limited { return }
    evidence_next_phase(q)
    outcomes:=q.e.overview.allocations[r.allocation].outcomes
    r.stop=.Unknown_Continuation
    for x,i in outcomes {
        if !evidence_charge(q) { return }
        if r.allocator>=0 && r.allocator!=x.allocator { continue }
        candidate:=memory_evidence(q.e,{.Outcome,r.allocation,i},q.phase,total_limit=q.budget-r.work)
        r.work+=candidate.work
        if evidence_passes_store(q,r.steps[:],candidate.steps[:],anchor) {
            clear(&r.steps); append(&r.steps,..candidate.steps[:])
            r.allocator=candidate.allocator; r.call=candidate.call if candidate.call!=0 else r.call
            r.fate=candidate.fate; r.possible=candidate.possible; r.stop=candidate.stop
            r.stop_reason=candidate.stop_reason
            r.outcome_record=candidate.outcome_record; r.branch=candidate.branch
            r.release_reasons=candidate.release_reasons; r.release_condition=candidate.release_condition; r.lifetime=candidate.lifetime
            return
        }
        if candidate.stop==.Search_Limit { r.stop=.Search_Limit; return }
    }
}

evidence_for_async :: proc(q:^Evidence_Search,index:int) {
    if index<0 || index>=len(q.e.overview.async_lifetimes) { return }
    r:=q.result; row:=q.e.overview.async_lifetimes[index]
    r.call=row.call; r.allocation=row.allocation; r.allocator=row.allocator
    r.possible=r.possible || row.possible
    r.stop=.Search_Limit if row.limited else .Async_Order if row.state==.Open || row.state==.Overlap else .Complete
    for step in row.steps { if !evidence_charge(q) { break }; evidence_append(r,step) }
}

evidence_for_borrow :: proc(q:^Evidence_Search,i:int) {
    if i<0 || i>=len(q.e.overview.borrows) { return }
    row:=q.e.overview.borrows[i]; r:=q.result
    r.possible=row.possible; r.allocation=row.allocation; r.allocator=row.allocator; r.call=row.call
    r.stop=.Search_Limit if row.limited else .Unknown_Origin if row.state==.Unknown else .Complete
    for step in row.steps { if !evidence_charge(q) { break }; evidence_append(r,step) }
}

evidence_for_warning :: proc(q:^Evidence_Search,wi:int) {
    idx:=q.e.index; o:=q.e.overview; r:=q.result
    if wi<0 || wi>=len(o.warnings) { return }
    w:=o.warnings[wi]; r.possible=w.possible; r.allocator=w.allocator
    if w.borrow_row>0 { evidence_for_borrow(q,w.borrow_row-1); return }
    if w.kind==.Async_Lifetime {
        evidence_for_async(q,w.async_row); return
    }
    if len(w.ordered_steps)>0 {
        r.allocation=w.allocation; r.call=w.ordered_call; r.fate=w.ordered_fate; r.stop=.Complete
        for step in w.ordered_steps { if !evidence_charge(q) { break }; evidence_append(r,step) }
        return
    }
    if w.kind==.Unreleased { evidence_for_outcome(q,w.allocation,w.outcome); return }
    r.stop=.Unknown_Origin; value:=0; site:=w.site; kind:=Memory_Evidence_Kind.Warning; contained:=false
    switch w.kind {
    case .Boundary_Cleanup:
        b:=idx.boundaries[w.boundary]; q.warning_guard=w.condition
        frame:=evidence_to_site(q,b.value,b.site,false)
        evidence_emit(q,{.Ownership_Transfer if b.kind==.Transfer else .Backing_Borrow,b.site,q.frames[frame].call})
        evidence_emit(q,{.Release_Attempt,w.site,q.frames[frame].call})
        r.stop=.Complete
        return
    case .Async_Lifetime: return
    case .Use_After_Free,.Double_Free:
        earlier:=idx.releases[w.earlier_release]; value=earlier.value; site=earlier.site; site.guard=earlier.guard; kind=.Release
    case .Allocator_Mismatch,.Possible_Release,.Arena_Release:
        ri:=w.reset_subject.index; release:=idx.releases[ri]; value=release.value; kind=.Release_Attempt
        if o.release_routes[ri]==.Bypassed && o.release_effects[ri]==.Effective { kind=.Release }
    case .Temp_Escape,.No_Release:
        si:=w.reset_subject.index
        if w.kind==.No_Release { si=o.owners[w.owner].unreleased_stores[0] }
        value=idx.stores[si].value; kind=.Field_Store; contained=true
    case .Context_Result:
        site.guard=GUARD_TRUE
        results:=q.e.results[site.entry]
        for result in results {
            if !evidence_charge(q) { break }
            for layer in 1..<CLEANUP_VALUE_LAYERS { evidence_enqueue(q,{cleanup_fact(result,layer),0,site.entry,0,GUARD_TRUE},-1) }
        }
    case .Unreleased:
    }
    q.warning_guard=w.condition if w.kind==.Use_After_Free || w.kind==.Double_Free else site.guard
    warning_frame:=evidence_to_site(q,value,site,contained)
    evidence_next_phase(q)
    call:=q.frames[warning_frame].call
    if w.kind==.Use_After_Free || w.kind==.Double_Free {
        evidence_bindings(q,{.Use,w.site,call},call,site.order)
        active:=evidence_guard(q,w.condition,warning_frame)
        if !evidence_release_route(q,w.earlier_release,warning_frame,active) { return }
        if w.prior_iteration {
            boundary:=site
            boundary.source=idx.iterations[idx.paths[site.path].iteration].loop.source
            boundary.text="Continue from the loop post to the next header"; boundary.label=boundary.text; boundary.binding=0
            evidence_emit(q,{.Loop_Back,boundary,call})
        }
        if w.kind==.Double_Free { _=evidence_release_route(q,w.second_release,warning_frame,active) }
        else { evidence_emit(q,{.Use,w.site,call}) }
    } else {
        if w.kind==.Possible_Release {
            evidence_allocator_reason(q,w.reset_subject.index)
            if idx.releases[w.reset_subject.index].guard!=GUARD_TRUE { r.release_reasons+={.Conditional} }
            r.possible=true
        }
        evidence_emit(q,{kind,site,call})
    }
}
memory_evidence :: proc(e:^Memory_Evidence_Index,selection:Memory_Evidence_Selection,limit:=MEMORY_EVIDENCE_WORK_LIMIT,reset_sites:^[dynamic]Evidence_Reset_Site=nil,total_limit:=2*MEMORY_EVIDENCE_WORK_LIMIT,
                        reuse:mem.Allocator={}) -> Memory_Evidence { // reuse is working memory the caller clears between searches
    r:=Memory_Evidence{selection=selection,allocation= -1,allocator= -1,fate=.Unresolved,stop=.Invalid_Selection,
                       steps=make([dynamic]Memory_Evidence_Step)}
    scratch:mem.Dynamic_Arena
    if e.overview.interrupted || cleanup_stopping(e.index) {
        r.stop=.Search_Limit; r.stop_reason="Analysis interrupted"; return r
    }
    if reuse.procedure==nil { mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator()) }
    defer if reuse.procedure==nil { mem.dynamic_arena_destroy(&scratch) }
    context.allocator=reuse if reuse.procedure!=nil else mem.dynamic_arena_allocator(&scratch)
    q:=Evidence_Search{e=e,result=&r,reset_sites=reset_sites,phase=clamp(limit,0,MEMORY_EVIDENCE_WORK_LIMIT),total_limit=max(0,total_limit)}
    q.budget=min(q.phase,q.total_limit)
    q.conditions.work=&r.work; q.conditions.work_limit=q.budget
    append(&q.frames,Evidence_Frame{})
    switch selection.kind {
    case .Field_Write: memory_field_evidence(&q,selection.index)
    case .Field_Release:
        if selection.index>=0 && selection.index<len(e.index.releases) {
            release:=e.index.releases[selection.index]
            effect:=e.overview.release_effects[selection.index]
            if effect==.Possible { evidence_allocator_reason(&q,selection.index) }
            if release.guard!=GUARD_TRUE { r.release_reasons+={.Conditional} }
            r.possible=release.guard!=GUARD_TRUE || effect==.Possible
            r.stop=.Complete
            endpoint:=Memory_Evidence_Kind.Release if effect==.Effective else .Release_Attempt
            _=evidence_release_route(&q,selection.index,0,evidence_guard(&q,release.guard,0),endpoint,show_conditions=true)
        }
    case .Borrow: evidence_for_borrow(&q,selection.index)
    case .Async:
        evidence_for_async(&q,selection.index)
    case .Ownership:
        if selection.index>=0 && selection.index<len(e.index.ownership) {
            row:=e.index.ownership[selection.index]
            r.ownership=selection.index+1; r.call=row.call; r.possible=row.state==.Conditional || row.guarded_release
            r.stop=.Search_Limit if row.limited else .Complete
            for step in row.steps {
                if !evidence_charge(&q) { break }
                step:=step
                if step.kind==.Release && e.overview.release_effects[row.release]!=.Effective {
                    step.kind=.Release_Attempt
                    if e.overview.release_effects[row.release]==.Possible { evidence_allocator_reason(&q,row.release) }
                    r.possible=r.possible || e.overview.release_effects[row.release]==.Possible
                }
                if step.kind==.Release && row.guarded_release { r.release_reasons+={.Conditional} }
                evidence_append(&r,step)
            }
        }
    case .Outcome,.Other_Branch: evidence_for_outcome(&q,selection.index,selection.outcome,selection.kind==.Other_Branch)
    case .Warning: evidence_for_warning(&q,selection.index)
    case .Store: evidence_for_store(&q,selection.index,selection.outcome)
    }
    if q.limited || q.conditions.limited {
        r.stop=.Search_Limit
        r.stop_reason="Evidence search budget exhausted" if r.work>=q.budget else "Condition search limit reached" if q.conditions.limited else "Evidence depth limit reached"
    }
    if r.fate==.Possibly_Released && r.stop==.Shared_Storage { r.release_reasons+={.Object_Identity} }
    if .Object_Identity in r.release_reasons && (r.stop==.Complete || r.stop==.Shared_Storage) {
        r.stop_reason="Ambiguous receiver · the release may target a different object"
    }
    if selection.kind==.Outcome && memory_managed_fate(r.fate) && r.stop!=.Complete {
        r.lifetime={.No_Match if r.stop==.Allocator_Managed else .Incomplete,0,r.stop}
    }
    return r
}

// Summarize the same full-budget path opened by the inspector. Retain only its
// endpoint in the background overview/cache, never thousands of full step lists.
memory_collect_allocator_lifetimes :: proc(idx:^Cleanup_Index,o:^Memory_Overview,prepared:^Memory_Evidence_Index=nil,out:=context.allocator) {
    jobs:[dynamic]Memory_Evidence_Selection
    for &allocation,i in o.allocations {
        for &outcome,j in allocation.outcomes {
            if memory_managed_fate(outcome.fate) { append(&jobs,{.Outcome,i,j}) }
        }
    }
    if len(jobs)==0 && prepared==nil || cleanup_stopping(idx) { return }
    Batch :: struct {
        lookup:Memory_Evidence_Index,
        jobs:[]Memory_Evidence_Selection,
        results:[]Memory_Lifetime_Evidence,
        next:int,
    }
    lookup_clock:=bench_now()
    lookup:Memory_Evidence_Index
    if prepared!=nil {
        // Only immutable facts belong to the published index. The overview
        // is returned by value, so its final owner must bind both pointers.
        context.allocator=out
        lookup=memory_evidence_index(idx,o)
        prepared^=lookup; prepared.index=nil; prepared.overview=nil
    } else { lookup=memory_evidence_index(idx,o) }
    batch:=Batch{lookup=lookup,jobs=jobs[:],results=make([]Memory_Lifetime_Evidence,len(jobs))}
    bench_end(.lifetime_index,lookup_clock)
    run :: proc(b:^Batch) {
        context.allocator=runtime.heap_allocator()
        for !cleanup_stopping(b.lookup.index) {
            i:=sync.atomic_add(&b.next,1)
            if i>=len(b.jobs) { break }
            task_clock:=bench_now()
            path:=memory_evidence(&b.lookup,b.jobs[i])
            b.results[i]=path.lifetime
            bench_end(.lifetime_tasks,task_clock); bench_add(.lifetime_work,path.work)
            when MEMORY_BENCH { if path.stop==.Search_Limit { bench_add(.lifetime_limits,1) } }
            delete(path.steps)
        }
    }
    // The lookup borrows the overview. Publish only after every reader joins.
    threads:[dynamic]^thread.Thread
    if count:=memory_workers(len(jobs),16,96); count>1 {
        for _ in 1..<count {
            t:=thread.create(proc(t:^thread.Thread) { run((^Batch)(t.data)) })
            if t==nil { break }
            t.data=&batch; append(&threads,t); thread.start(t)
        }
    }
    when MEMORY_BENCH { bench_storage.lifetime_workers=1+len(threads) }
    run(&batch)
    for t in threads { thread.join(t); thread.destroy(t) }
    if cleanup_stopping(idx) { return }
    for job,i in jobs { o.allocations[job.index].outcomes[job.outcome].lifetime=batch.results[i] }
}
