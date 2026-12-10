package engine

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:slice"

// Each search starts at one allocation in one synchronous invocation. When
// it escapes the seed invocation, replay from the allocation with the newly
// discovered caller on its spine. Two calls returning new(T) never share a
// history just because their allocations have the same source location.
MEMORY_ORDER_WORK_LIMIT :: 131_072

Memory_Order_Observation :: struct { site:Cleanup_Site, release:int, backing:bool }
Memory_Order_Hit :: struct { using observation:Memory_Order_Observation, node,frame:int, guard:Cleanup_Predicate }
Memory_Order_Parent :: struct { node,previous:int }
Memory_Order_Graph :: struct {
    edges,local_edges:map[int][dynamic]Cleanup_Arc,
    return_edges:map[[2]int][dynamic]Cleanup_Arc,
    arguments:map[int][dynamic][2]int, // actual value and argument annotation
    open_calls:map[int]bool,
    local_uses:map[[2]int][dynamic]int,
    callers:map[int][dynamic]int,
}
Memory_Order_Search :: struct {
    using graph:Memory_Order_Graph,
    outward:map[int]bool,
    selected,requested:map[[3]int]bool, // leaf pair needing the caller's Boolean binding
    specialize:map[int]bool,
    warnings:^[dynamic]Memory_Warning,
    coarse:bool,
    coarse_ids:map[Evidence_Key]int,
    // The preliminary search only needs identity and predecessor indices.
    // Full source steps are retained by the subsequent witness search.
    candidates:[dynamic]Evidence_Key, parent_head:[dynamic]int, parents:[dynamic]Memory_Order_Parent,
    relevant_states:map[Evidence_Key]bool,
    receivers:map[[3]int][2]Cleanup_Predicate, // paths to this object or to a different known object
}

memory_order_receiver_choice :: proc(q:^Evidence_Search,choices:[2]Cleanup_Predicate,other:bool) -> Cleanup_Predicate {
    i:=1 if other else 0
    selected,alternative:=choices[i],choices[1-i]
    if cleanup_and(&q.conditions,selected,alternative)==GUARD_FALSE { return selected }
    // A may-alias merge can admit either receiver under the same guard.
    return cleanup_and(&q.conditions,selected,cleanup_or(&q.conditions,-alternative,GUARD_UNKNOWN))
}
memory_order_receiver :: proc(q:^Evidence_Search,value,frame,object,depth:int) -> [2]Cleanup_Predicate {
    idx:=q.e.index; result:=[2]Cleanup_Predicate{GUARD_FALSE,GUARD_FALSE}
    if value in idx.objects { result[0 if value==object else 1]=GUARD_TRUE; return result }
    key:=[3]int{value,frame,object}
    if cached,ok:=q.ordered.receivers[key]; ok { return cached }
    if depth>=MEMORY_EVIDENCE_CALL_DEPTH || !evidence_charge(q) { q.limited=true; return result }
    q.ordered.receivers[key]=result
    incoming:=cleanup_edges(idx.backward,value)
    for arc in incoming.arcs {
        edge:=cleanup_bound(incoming,arc)
        if edge.kind!=.Flow || idx.shared[edge.to] || q.e.modes[abs(edge.call)]!=.Call { continue }
        parent:=frame
        if edge.call<0 {
            if frame==0 || -edge.call!=q.frames[frame].call { continue }
            parent=q.frames[frame].outer
        } else if edge.call>0 {
            parent=evidence_frame(q,frame,edge.call)
            if parent<0 { break }
        }
        guard:=GUARD_TRUE
        if edge.evidence!=0 {
            step:=idx.evidence[edge.evidence-1]; if step.kind==.Callback { continue }
            guard=evidence_guard(q,step.site.guard,parent if edge.call<0 else frame)
        }
        // Resolving an embedded receiver can itself cross a field read.
        // Carry the enclosing object's check through that read as well.
        key:=[2]int{edge.to,value}
        if choice,ok:=idx.receiver_edges[key]; ok {
            receivers:=memory_order_receiver(q,choice.base,frame,choice.object,depth+1)
            guard=cleanup_and(&q.conditions,guard,memory_order_receiver_choice(q,receivers,choice.other))
        }
        if path,ok:=idx.order_guards[key]; ok { guard=cleanup_and(&q.conditions,guard,evidence_guard(q,path,frame)) }
        if guard==GUARD_FALSE { continue }
        choices:=memory_order_receiver(q,edge.to,parent,object,depth+1)
        for p,i in choices { result[i]=cleanup_or(&q.conditions,result[i],cleanup_and(&q.conditions,guard,p)) }
    }
    q.ordered.receivers[key]=result
    return result
}

// Project both endpoints onto their first common activation. Only the call
// boundary has an order in its caller. Source offsets in two callees do not.
memory_order_project :: proc(q:^Evidence_Search,a,b:Memory_Order_Hit) -> (first,last:Cleanup_Site,common:int) {
    first=a.site; last=b.site; left,right:=a.frame,b.frame
    for left!=right {
        if q.frames[left].depth>=q.frames[right].depth {
            f:=q.frames[left]; first=q.e.index.call_sites[f.call]; left=f.outer
        } else {
            f:=q.frames[right]; last=q.e.index.call_sites[f.call]; right=f.outer
        }
    }
    return first,last,left
}
memory_order_call :: proc(q:^Evidence_Search,frame,common:int) -> int {
    if frame==common { return q.frames[frame].call }
    frame:=frame
    for q.frames[frame].outer!=common { frame=q.frames[frame].outer }
    return q.frames[frame].call
}

Memory_Order_Point :: struct { step:Memory_Evidence_Step, frame:int }
// A call's argument precedes events inside it and its result follows them.
// The two boundary steps can have exactly the same source span and order.
memory_order_compare :: proc(q:^Evidence_Search,a,b:Memory_Order_Point) -> (order:int,compatible:bool) {
    left:=Memory_Order_Hit{frame=a.frame,observation={site=a.step.site}}
    right:=Memory_Order_Hit{frame=b.frame,observation={site=b.step.site}}
    x,y,common:=memory_order_project(q,left,right)
    if x.entry!=y.entry { return 0,false }
    if x.order<y.order { return -1,memory_runs_after(q.e.index,x,y) }
    if x.order>y.order { return 1,memory_runs_after(q.e.index,y,x) }
    phase :: proc(point:Memory_Order_Point,common:int) -> int {
        if point.frame!=common { return 0 }
        #partial switch point.step.kind {
        case .Argument: return -1
        case .Result,.Call_Write: return 1
        case: return 0
        }
    }
    return phase(a,common)-phase(b,common),true
}

// Both routes must describe the same execution, including the return that
// delivered the alias. A freeing error arm that returns nil cannot be joined
// with the success arm's return of live storage, even across two outer calls.
memory_order_witness :: proc(q:^Evidence_Search,ai,origin:int,a,b:Memory_Order_Hit,out:mem.Allocator) -> []Memory_Evidence_Step {
    idx:=q.e.index
    points:=[dynamic]Memory_Order_Point{}
    seen:map[Memory_Order_Point]bool
    insert :: proc(q:^Evidence_Search,points:^[dynamic]Memory_Order_Point,seen:^map[Memory_Order_Point]bool,p:Memory_Order_Point) -> bool {
        if seen^[p] { return true }
        seen^[p]=true; position:=len(points^)
        for other,i in points^ {
            if !evidence_charge(q) { return false }
            order,compatible:=memory_order_compare(q,p,other)
            if !compatible { return false }
            if order<0 { position=min(position,i) }
        }
        inject_at(points,position,p)
        return true
    }
    if !insert(q,&points,&seen,{{.Allocation,idx.allocations[ai].site,q.frames[origin].call},origin}) { return nil }
    for hit in ([2]Memory_Order_Hit{a,b}) {
        route:=[dynamic]int{}
        for i:=hit.node;i>=0;i=q.nodes[i].parent { if evidence_has_site(q.nodes[i].edge) { append(&route,i) } }
        for i:=len(route)-1;i>= -1;i-=1 {
            frame:=hit.frame
            step:=Memory_Evidence_Step{.Release if hit.release>=0 else .Use,hit.site,q.frames[frame].call}
            if i>=0 {
                n:=q.nodes[route[i]]; step=evidence_link_step(n.edge); frame=n.frame
                if step.kind==.Argument {
                    frame=q.frames[frame].outer
                    if object,field:=idx.order_field_inputs[cleanup_fact_value(n.fact)]; field {
                        args:=q.ordered.arguments[step.call]; binding:=-1
                        for arg in args {
                            if choices:=memory_order_receiver(q,arg[0],frame,object,0); choices[0]==GUARD_FALSE || choices[1]!=GUARD_FALSE { continue }
                            id:=idx.evidence[arg[1]-1].site.binding
                            if binding>=0 && binding!=id { binding=0; break }
                            binding=id
                        }
                        if binding>0 { step.site.binding=binding }
                    }
                }
            }
            bindings:=[dynamic]int{}
            for id:=step.site.binding;id!=0;id=idx.evidence[id-1].site.binding {
                if !evidence_charge(q) { return nil }
                append(&bindings,id)
            }
            for j:=len(bindings)-1;j>=0;j-=1 {
                assignment:=idx.evidence[bindings[j]-1]; assignment.call=q.frames[frame].call
                bound:=Memory_Order_Point{assignment,frame}
                if order,_:=memory_order_compare(q,bound,points[0]); order<0 { continue }
                if !insert(q,&points,&seen,bound) { return nil }
            }
            if !insert(q,&points,&seen,{step,frame}) { return nil }
        }
    }
    if q.limited || q.conditions.limited { return nil }
    steps:=make([]Memory_Evidence_Step,len(points),out)
    for point,i in points { steps[i]=point.step }
    return steps
}

// Discover invocation spines on a compact overapproximation first. Only
// rebuild predicates and provenance on spines with an ordered pair. Long
// paths that only export a result or only read it need no guard expansion.
memory_order_candidate :: proc(q:^Evidence_Search,origin:int,a:Cleanup_Allocation,obs:map[int][dynamic]Memory_Order_Observation) -> bool {
    q.ordered.coarse=true; defer { q.ordered.coarse=false }
    clear(&q.ordered.coarse_ids); clear(&q.ordered.candidates); clear(&q.ordered.relevant_states)
    clear(&q.ordered.parent_head); clear(&q.ordered.parents)
    evidence_start(q,a.value,1,a.site.entry,0,origin,GUARD_TRUE)
    hits:map[int][dynamic]Memory_Order_Hit; releases:=[dynamic]Memory_Order_Hit{}
    for head:=0;head<len(q.ordered.candidates) && !q.limited;head+=1 {
        n:=q.ordered.candidates[head]; observations:=obs[cleanup_fact_value(n.fact)]
        for ob in observations {
            if !evidence_in_entry(q,n,ob.site.entry) { continue }
            hit:=Memory_Order_Hit{ob,head,n.frame,GUARD_TRUE}
            list:=hits[n.frame]; append(&list,hit); hits[n.frame]=list
            if ob.release>=0 { append(&releases,hit) }
        }
        evidence_expand_key(q,head,false,n)
    }
    if q.limited { return false }
    frames:=[dynamic]int{}; for frame in hits { append(&frames,frame) }; slice.sort(frames[:])
    seeds:=[dynamic]int{}
    viable:map[int]bool
    for release in releases { for frame in frames {
        list:=hits[frame]
        if frame==release.frame { continue }
        for use in list {
            if viable[release.node] && viable[use.node] { continue }
            if !evidence_charge(q) { return false }
            first,last,common:=memory_order_project(q,release,use)
            if origin!=0 && common!=0 && !q.ordered.selected[{release.release,use.site.entry,use.site.order}] && memory_order_call(q,origin,0)==memory_order_call(q,common,0) { continue }
            if !memory_runs_after(q.e.index,first,last) { continue }
            for node in ([2]int{release.node,use.node}) {
                if !viable[node] { viable[node]=true; append(&seeds,node) }
            }
        }
    } }
    for head:=0;head<len(seeds);head+=1 {
        node:=seeds[head]; q.ordered.relevant_states[q.ordered.candidates[node]]=true
        for i:=q.ordered.parent_head[node];i!=0; {
            link:=q.ordered.parents[i-1]; i=link.previous
            if !viable[link.node] { viable[link.node]=true; append(&seeds,link.node) }
        }
    }
    return len(seeds)>0
}

// Refine a project-wide "possible allocator" match only along a single
// caller-specific binding. Widened or alternative allocator paths retain the
// overview's possible effect.
memory_order_allocator_source :: proc(q:^Evidence_Search,value,frame:int) -> [2]int {
    idx:=q.e.index; value,frame:=value,frame
    for _ in 0..<MEMORY_EVIDENCE_CALL_DEPTH {
        if value==0 || !evidence_charge(q) { return {} }
        if value==idx.heap_allocator { return {value,0} }
        if idx.arena_values[value] || idx.shared[value] { return {value,frame} }
        edges:=cleanup_edges(idx.backward,value); parent:=[2]int{}
        for arc in edges.arcs {
            edge:=cleanup_bound(edges,arc)
            if edge.kind!=.Flow || edge.call>0 { return {} }
            outer:=frame
            if edge.call<0 {
                if frame==0 || q.frames[frame].call!= -edge.call { continue }
                outer=q.frames[frame].outer
            }
            next:=[2]int{edge.to,outer}
            if parent[0]!=0 && parent!=next { return {} }
            parent=next
        }
        if parent[0]==0 { return {value,frame} }
        value,frame=parent[0],parent[1]
    }
    return {}
}

// An allocation can stay inside a procedure whose caller decides whether
// it frees the field. Replay only pairs depending on a bound outer formal.
memory_order_specialize :: proc(q:^Evidence_Search,guard:Cleanup_Predicate,pair:[3]int) -> bool {
    if abs(guard)<=1 { return false }
    idx:=q.e.index; pending:=[dynamic]Cleanup_Predicate{}; append(&pending,guard)
    seen:map[Cleanup_Predicate]bool
    for head:=0;head<len(pending);head+=1 {
        p:=abs(pending[head]); if p<=1 || seen[p] { continue }
        if !evidence_charge(q) { break }; seen[p]=true
        node:=cleanup_decision_at(&q.conditions,p)
        if formal,ok:=idx.release_params[node.variable]; ok {
            // Variables from a nested activation use IDs above idx.next.
            calls:=q.ordered.callers[formal[0]]
            for call in calls {
                if q.e.modes[call]!=.Call || idx.boolean_args[{call,node.variable}]==GUARD_UNKNOWN { continue }
                for parent in calls {
                    if q.e.modes[parent]==.Call { q.ordered.outward[parent]=true; q.ordered.specialize[parent]=true }
                }
                q.ordered.requested[pair]=true; return true
            }
        }
        append(&pending,node.low,node.high)
    }
    return false
}

memory_order_report :: proc(q:^Evidence_Search,ai,origin:int,a,b:Memory_Order_Hit,out:mem.Allocator,known:map[[3]int][dynamic]int) -> bool {
    if a.frame==b.frame { return false } // the local pass handles both events
    idx:=q.e.index; o:=q.e.overview
    first,last,common:=memory_order_project(q,a,b)
    if !memory_runs_after(idx,first,last) { return false }
    // A longer seed spine replays everything inside its previous outer call.
    // Emit only witnesses for which the additional caller matters.
    pair:=[3]int{a.release,b.site.entry,b.site.order}
    if origin!=0 && common!=0 && !q.ordered.selected[pair] && memory_order_call(q,origin,0)==memory_order_call(q,common,0) { return false }
    if cleanup_and(&q.conditions,a.guard,b.guard)==GUARD_FALSE { return false }
    kind:=Memory_Warning_Kind.Double_Free if b.release>=0 else .Use_After_Free
    // A parameter-release summary may already report this pair in its
    // caller, with its own full leaf witness. A local pointer observation
    // can cover just the operand of the dereference recorded here.
    local:=known[{int(kind),first.entry,first.order}]
    for wi in local {
        w:=o.warnings[wi]
        if w.site.entry==last.entry && w.site.path==last.path &&
           w.site.source.offset>=last.source.offset && w.site.source.end_offset<=last.source.end_offset { return false }
    }
    if kind==.Use_After_Free && b.frame==common {
        local_uses:=q.ordered.local_uses[{last.entry,last.source.offset}]
        for wi in local_uses {
            w:=o.warnings[wi]
            // The later, unconditional local free is already the cause shown
            // for this dereference. The earlier call can still double-free.
            if !w.possible && w.site.path==last.path && w.related.path==last.path &&
               w.site.source.end_offset<=last.source.end_offset && memory_runs_after(idx,first,w.related) { return false }
        }
    }
    reached:=evidence_guard(q,b.site.guard,b.frame)
    for f:=b.frame;f!=0;f=q.frames[f].outer {
        frame:=q.frames[f]; reached=evidence_site_guard(q,reached,idx.call_sites[frame.call],frame.outer)
    }
    active:=cleanup_and(&q.conditions,a.guard,b.guard)
    if memory_order_specialize(q,active,pair) { return false }
    possible:=cleanup_and(&q.conditions,reached,-active)!=GUARD_FALSE || loop_optional_site(idx,b.site)
    allocator:=-1; fate:=Memory_Fate.Unresolved; matched:=false
    for x in o.allocations[ai].outcomes {
        frame:=origin; compatible:=true
        for path:=x.path;path!=nil && frame!=0;path=path.outer {
            if path.call!=q.frames[frame].call { compatible=false; break }
            frame=q.frames[frame].outer
        }
        if !compatible { continue }
        if !matched { allocator=x.allocator; fate=x.fate; matched=true }
        else {
            if allocator!=x.allocator { allocator= -1 }
            if fate!=x.fate { fate=.Mixed }
        }
    }
    for hit in ([2]Memory_Order_Hit{a,b}) {
        if hit.release<0 { continue }
        effect:=o.release_effects[hit.release]
        if allocator>=0 { if specific,ok:=o.allocators[allocator].effects[hit.release]; ok { effect=specific } }
        if effect==.Possible && allocator>=0 && o.allocators[allocator].free_mode==.Individual {
            allocated:=memory_order_allocator_source(q,idx.allocations[ai].arena,origin)
            supplied:=memory_order_allocator_source(q,idx.releases[hit.release].allocator,hit.frame)
            if allocated[0]!=0 && allocated==supplied { effect=.Effective }
        }
        if effect==.Rejected || effect==.Mismatch { return false }
        possible=possible || effect==.Possible
    }
    for hit in ([2]Memory_Order_Hit{a,b}) {
        for frame:=hit.frame;frame!=common;frame=q.frames[frame].outer {
            call:=q.frames[frame].call
            possible=possible || len(idx.call_targets[call])>1 || q.ordered.open_calls[call]
        }
    }
    steps:=memory_order_witness(q,ai,origin,a,b,out)
    if len(steps)==0 || q.limited || q.conditions.limited { return false }
    call:=memory_order_call(q,b.frame,common)
    if call==0 { call=memory_order_call(q,a.frame,common) }
    if q.ordered.selected[pair] && origin!=0 {
        call=memory_order_call(q,origin,0)
        // Name the actual call that selected this execution of the allocator.
        prefix:=make([]Memory_Evidence_Step,q.frames[origin].depth+len(steps),out)
        length:=q.frames[origin].depth; copy(prefix[length:],steps)
        for f:=origin;f!=0;f=q.frames[f].outer {
            length-=1; id:=q.frames[f].call; prefix[length]={.Argument,idx.call_sites[id],id}
        }
        delete(steps,out); steps=prefix
    }
    append(q.ordered.warnings,Memory_Warning{kind=kind,possible=possible,site=b.site,related=a.site,has_related=true,
        owner= -1,allocator=allocator,allocation=ai,earlier_release=a.release,second_release=b.release,
        backing_access=b.backing,ordered_steps=steps,ordered_call=call,ordered_fate=fate})
    return true
}

memory_order_check :: proc(q:^Evidence_Search,ai,origin:int,observations:map[int][dynamic]Memory_Order_Observation,
    out:mem.Allocator,known:map[[3]int][dynamic]int) {
    allocation:=q.e.index.allocations[ai]
    guard:=evidence_guard(q,allocation.site.guard,origin)
    for f:=origin;f!=0;f=q.frames[f].outer {
        frame:=q.frames[f]; guard=evidence_site_guard(q,guard,q.e.index.call_sites[frame.call],frame.outer)
    }
    evidence_start(q,allocation.value,1,allocation.site.entry,allocation.site.order,origin,guard)
    hits:map[int][dynamic]Memory_Order_Hit
    releases:=[dynamic]Memory_Order_Hit{}
    for head:=0;head<len(q.nodes) && !q.limited;head+=1 {
        n:=q.nodes[head]
        obs:=observations[cleanup_fact_value(n.fact)]; for ob in obs {
            if !evidence_charge(q) { break }
            if !evidence_in_entry(q,n.key,ob.site.entry) || !evidence_in_order(n.key,ob.site,false) { continue }
            active:=evidence_site_guard(q,n.guard,ob.site,n.frame)
            if active!=GUARD_FALSE {
                hit:=Memory_Order_Hit{ob,head,n.frame,active}
                list:=hits[n.frame]; append(&list,hit); hits[n.frame]=list
                if ob.release>=0 { append(&releases,hit) }
            }
        }
        evidence_expand(q,head,false)
    }
    frames:=[dynamic]int{}; for frame in hits { append(&frames,frame) }; slice.sort(frames[:])
    paired:map[[4]int]bool
    for a in releases {
        if q.limited { break }
        for frame in frames {
            list:=hits[frame]
            if frame==a.frame { continue }
            for b in list {
                if !evidence_charge(q) { break }
                key:=[4]int{a.release,a.frame,b.site.order,b.frame}
                if !paired[key] && memory_order_report(q,ai,origin,a,b,out,known) { paired[key]=true }
            }
        }
    }
}

memory_order_hazards :: proc(idx:^Cleanup_Index,o:^Memory_Overview,out:mem.Allocator,budget:int,allocation_roles:[]u8,incoming:map[int][dynamic]int=nil) {
    stage:=bench_now()
    observations:map[int][dynamic]Memory_Order_Observation
    add :: proc(m:^map[int][dynamic]Memory_Order_Observation,v:int,ob:Memory_Order_Observation) {
        if v==0 { return }
        list:=m^[v]; append(&list,ob); m^[v]=list
    }
    for r,i in idx.releases {
        if r.through!=0 || r.value==0 { continue }
        site:=r.site; site.guard=r.guard
        value:=idx.ownership_targets[i] if i in idx.ownership_targets else r.value
        add(&observations,value,{site,i,false})
    }
    for u in idx.dereferences { add(&observations,u.value,{u.site,-1,false}) }
    for u in idx.reads { if u.kind==.Backing { add(&observations,u.value,{u.site,-1,true}) } }
    if len(observations)==0 { return }
    // Context-insensitive pruning only. An actual witness must pass the
    // matched-call, receiver, allocator, source-order and guard checks.
    relevant:=make([]bool,idx.next+1); queue:=[dynamic]int{}
    // Ordered witnesses start at an allocation in layer 1 and follow only
    // Flow edges. Reuse the forward closure so a read-only branch of the
    // project that no allocation reaches cannot enlarge this reverse walk.
    fresh:map[int]bool
    for a in idx.allocations { if !a.grows_existing { fresh[a.value]=true } }
    can_release:=make([]bool,len(idx.allocations))
    head:=0
    // An ordered hazard needs a release and a later observation. First
    // mark allocations that could reach any release, then extend that same
    // reverse walk to include reads for the full witness search.
    for release_only in ([2]bool{true,false}) {
        for v,items in observations {
            if relevant[v] || allocation_roles[v] & (1<<1)==0 || idx.shared[v] || idx.fallback[v] { continue }
            if release_only {
                found:=false
                for item in items { if item.release>=0 { found=true; break } }
                if !found { continue }
            }
            relevant[v]=true; append(&queue,v)
        }
        for ;head<len(queue);head+=1 {
            if head%1024==0 && cleanup_stopping(idx) { return }
            if fresh[queue[head]] { continue }
            edges:=cleanup_edges(idx.backward,queue[head])
            for arc in edges.arcs {
                edge:=cleanup_bound(edges,arc)
                v:=edge.to
                if edge.kind!=.Flow || relevant[v] || allocation_roles[v] & (1<<1)==0 || idx.shared[v] || idx.fallback[v] { continue }
                relevant[v]=true; append(&queue,v)
            }
        }
        if release_only {
            any_release:=false
            for a,i in idx.allocations { can_release[i]=relevant[a.value]; any_release=any_release || can_release[i] }
            if !any_release { return }
        }
    }
    bench_lap(.order_slice,&stage)
    lookup:=Memory_Evidence_Index{index=idx,overview=o}
    open_calls:map[int]bool
    for record in idx.indirect { lookup.modes[record.call]=.Call if record.inline_callback else record.mode; open_calls[record.call]=record.possible_external }
    for call,entries in idx.call_targets { for entry in entries { lookup.targets[{call,entry}]=true } }
    arguments:map[int][dynamic][2]int
    // Only field-input witnesses consult sibling arguments. Keep every
    // argument of those calls in the original actual/edge order.
    needed:map[int]bool
    edges,local_edges:map[int][dynamic]Cleanup_Arc
    return_edges:map[[2]int][dynamic]Cleanup_Arc
    for value in queue {
        list:=cleanup_edges(idx.forward,value)
        for arc in list.arcs {
            edge:=cleanup_bound(list,arc)
            if edge.kind!=.Flow || fresh[edge.to] || !relevant[edge.to] || lookup.modes[abs(edge.call)]!=.Call { continue }
            if edge.evidence!=0 && idx.evidence[edge.evidence-1].kind==.Callback { continue }
            kept:=arc
            if list.shift!=nil { kept=cleanup_arc(edge,context.allocator) }
            if transfer,ok:=idx.order_transfers[{value,edge.to}]; ok {
                edge.evidence=transfer
                kept=cleanup_arc(edge,context.allocator)
            }
            if edge.to in idx.order_field_inputs {
                if edge.evidence==0 {
                    if edge.call>0 { needed[edge.call]=true }
                } else if step:=&idx.evidence[edge.evidence-1]; step.kind==.Argument { needed[step.call]=true }
            }
            cleanup_append_edge(&edges,value,kept)
            if edge.call>=0 {
                cleanup_append_edge(&local_edges,value,kept)
            } else {
                cleanup_append_edge(&return_edges,[2]int{value,-edge.call},kept)
            }
        }
    }
    bench_lap(.order_graph,&stage)
    if len(needed)>0 {
        for actual in 1..=idx.next {
            if actual%4096==0 && cleanup_stopping(idx) { return }
            window:=cleanup_edges(idx.forward,actual)
            for arc in window.arcs {
                if arc.endpoint>=0 { continue } // unannotated Flow
                edge:=cleanup_bound(window,arc)
                if edge.call<=0 || edge.evidence==0 || !needed[edge.call] || idx.evidence[edge.evidence-1].kind!=.Argument { continue }
                _,args,_,_:=map_entry(&arguments,edge.call)
                append(args,[2]int{actual,edge.evidence})
            }
        }
    }
    bench_lap(.order_arguments,&stage)
    known:map[[3]int][dynamic]int
    local_uses:map[[2]int][dynamic]int
    for w,i in o.warnings {
        if w.kind==.Use_After_Free {
            key:=[2]int{w.site.entry,w.site.source.offset}; list:=local_uses[key]; append(&list,i); local_uses[key]=list
        }
        if w.kind==.Double_Free || w.kind==.Use_After_Free {
            key:=[3]int{int(w.kind),w.related.entry,w.related.order}; list:=known[key]
            append(&list,i); known[key]=list
        }
    }
    callers:=incoming if incoming!=nil else memory_callers(idx)
    job:=Memory_Order_Job{
        lookup=&lookup,observations=observations,known=known,budget=budget,
        graph={edges=edges,local_edges=local_edges,return_edges=return_edges,arguments=arguments,
               open_calls=open_calls,local_uses=local_uses,callers=callers},
    }
    for eligible,ai in can_release { if eligible { append(&job.allocations,ai) } }
    job.results=make([]Memory_Order_Result,len(job.allocations))
    // A single allocation owns its work budget and evidence search. Keep
    // short batches on this thread and publish results in allocation order.
    // The engine benchmark has only 153 eligible allocations but nearly
    // nine million order steps. A grain of 64 left most readers idle.
    count:=memory_workers(len(job.allocations),12,128)
    workers:=make([]Memory_Order_Worker,count)
    for &w in workers {
        w.job=&job
        mem.dynamic_arena_init(&w.output,runtime.heap_allocator(),runtime.heap_allocator())
    }
    threads:[dynamic]^thread.Thread
    batch_clock:=bench_now()
    for &w in workers[1:] {
        t:=thread.create(proc(t:^thread.Thread) { memory_order_worker((^Memory_Order_Worker)(t.data)) })
        if t==nil { break }
        t.data=&w; append(&threads,t); thread.start(t)
    }
    when MEMORY_BENCH { bench_storage.order_workers=1+len(threads) }
    memory_order_worker(&workers[0])
    for t in threads { thread.join(t); thread.destroy(t) }
    bench_end(.order_batch,batch_clock)
    when MEMORY_BENCH { bench_add(.order_slots_ns,int(bench_now()-batch_clock)*(1+len(threads))) }
    defer for &w in workers { mem.dynamic_arena_destroy(&w.output) }
    if cleanup_stopping(idx) { return }
    for r,i in job.results {
        if r.limited {
            o.order_limited+=1; o.allocations[job.allocations[i]].order_limited=true
        }
        for w in r.warnings {
            w:=w; w.ordered_steps=slice.clone(w.ordered_steps,out)
            append(&o.warnings,w)
        }
    }
}

Memory_Order_Result :: struct { warnings:[dynamic]Memory_Warning, limited:bool }
Memory_Order_Job :: struct {
    lookup:^Memory_Evidence_Index, graph:Memory_Order_Graph,
    observations:map[int][dynamic]Memory_Order_Observation, known:map[[3]int][dynamic]int,
    allocations:[dynamic]int, results:[]Memory_Order_Result, next,budget:int,
}
Memory_Order_Worker :: struct { job:^Memory_Order_Job, output:mem.Dynamic_Arena }

memory_order_worker :: proc(w:^Memory_Order_Worker) {
    job:=w.job
    idx:=job.lookup.index
    out:=mem.dynamic_arena_allocator(&w.output)
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    for !cleanup_stopping(idx) {
        i:=sync.atomic_add(&job.next,1)
        if i>=len(job.allocations) { break }
        task_clock:=bench_now()
        ai:=job.allocations[i]; allocation:=idx.allocations[ai]
        mem.dynamic_arena_reset(&scratch)
        search:=Memory_Order_Search{graph=job.graph,warnings=&job.results[i].warnings}
        search.warnings.allocator=out
        result:Memory_Evidence
        q:=Evidence_Search{e=job.lookup,result=&result,ordered=&search,closed=true,budget=job.budget}
        q.conditions.work=&result.work; q.conditions.work_limit=q.budget
        append(&q.frames,Evidence_Frame{})
        Origin :: struct { frame:int, selected:map[[3]int]bool }
        origins:=[dynamic]Origin{}; append(&origins,Origin{})
        for visit:=0;visit<len(origins) && !q.limited;visit+=1 {
            origin:=origins[visit].frame; search.selected=origins[visit].selected; search.requested=nil
            clear(&search.specialize); clear(&search.outward)
            if memory_order_candidate(&q,origin,allocation,job.observations) && !q.limited {
                memory_order_check(&q,ai,origin,job.observations,out,job.known)
            }
            spine:=[dynamic]int{}
            for f:=origin;f!=0;f=q.frames[f].outer { append(&spine,q.frames[f].call) }
            calls:=[dynamic]int{}; for call in search.outward { append(&calls,call) }; slice.sort(calls[:])
            for call in calls {
                if !evidence_charge(&q) { break }
                frame:=evidence_frame(&q,0,call)
                for i:=len(spine)-1;i>=0 && frame>=0;i-=1 { frame=evidence_frame(&q,frame,spine[i]) }
                if frame>=0 { append(&origins,Origin{frame,search.requested if search.specialize[call] else nil}) }
            }
        }
        job.results[i].limited=q.limited || q.conditions.limited
        bench_add(.order_work,result.work); bench_end(.order_tasks,task_clock)
    }
}
