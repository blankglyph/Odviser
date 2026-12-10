package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import ast "core:odin/ast"

// The thread operations have distinct contracts. A termination request or an
// SDL watch removal does not prove that an in-flight invocation has returned.
Memory_Async_Event_Kind :: enum { Join, Done, Cancel, Remove_Watch }
Memory_Async_Event :: struct { kind:Memory_Async_Event_Kind, site:Cleanup_Site, handle,callback:int, success:Cleanup_Predicate }
Memory_Async_Test :: struct { handle:int, nonnil:Cleanup_Predicate, site:Cleanup_Site }
cleanup_thread_handle_type :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,typ:string)->bool {
    if scope==nil || !strings.has_prefix(typ,"^") || !strings.has_suffix(typ,".Thread") { return false }
    imports:=b.imports[scope.file]
    return imports[typ[1:len(typ)-len(".Thread")]]=="core:thread"
}
Memory_Stack_Address :: struct { scope:int, declaration:Cleanup_Site }
memory_async_event_kind :: proc(name:string)->(Memory_Async_Event_Kind,bool) {
    switch name {
    case "core:thread.join","core:thread.join_multiple","core:thread.destroy": return .Join,true
    case "core:thread.is_done": return .Done,true
    case "core:thread.terminate": return .Cancel,true
    }
    return .Join,false
}
cleanup_async_event :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,args:[]Cleanup_Value,kind:Memory_Async_Event_Kind,name:string,decl:^Catalog_Entry)->Cleanup_Value {
    idx:=r.b.index
    site:=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n.expr))
    event:=Memory_Async_Event{site=site,kind=kind,success=GUARD_TRUE}
    if kind==.Done { event.success=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE) }
    if name=="core:thread.join_multiple" {
        for arg in args { event.handle=arg.id; append(&idx.async_events,event) }
    } else {
        pos:=cleanup_argument_index(n.args,"thread",0)
        if kind==.Remove_Watch {
            pos=cleanup_argument_index(n.args,decl.params[1].name,1)
            cb:=cleanup_argument_index(n.args,decl.params[0].name,0)
            if cb>=0 { event.callback=args[cb].id }
        }
        if pos>=0 { event.handle=args[pos].id; append(&idx.async_events,event) }
    }
    if kind==.Done { return {predicate=event.success} }
    return {}
}
cleanup_stack_address :: proc(r:^Cleanup_Reader,expr:^ast.Expr)->int {
    x:=ast.unparen_expr(expr)
    for {
        field,selector:=x.derived.(^ast.Selector_Expr); if !selector { break }
        _,base:=cleanup_lvalue(r,field.expr)
        if base.pointer { return 0 }
        x=ast.unparen_expr(field.expr)
    }
    slot:=r.names[name_of(x)]
    address:=r.b.local_scopes[slot]
    if address.scope==0 { return 0 }
    if slot not_in r.b.index.async_stack {
        r.b.index.async_stack[slot]=address
        r.b.address_scopes[address.scope]=true
    }
    return slot
}
cleanup_async_scope_end :: proc(r:^Cleanup_Reader,frame:^Cleanup_Unwind) {
    if !r.b.address_scopes[frame.scope_id] { return }
    site:=cleanup_site(r,frame.extent,"End of local storage")
    // The block span supplies its closing source position on both normal and
    // early exits. Actual ordering comes from the unwind after its defers.
    end:=frame.extent.end
    site.source.line=end.line; site.source.column=max(1,end.column-1)
    site.source.offset=max(site.source.offset,site.source.end_offset-1)
    site.text="End of local storage"
    invalidation_snapshot(r,site)
    ends:=r.b.index.scope_ends[frame.scope_id]; append(&ends,site); r.b.index.scope_ends[frame.scope_id]=ends
}

Memory_Async_Member :: struct { arg,value:int, name:string }
// Preserve the field value at the handoff. Copying an Odin record duplicates
// its descriptor, but its pointer and slice fields still borrow their referents.
cleanup_async_members :: proc(r:^Cleanup_Reader,record:^Cleanup_Indirect,arg:int,v:Cleanup_Value) {
    if v.id==0 { return }
    fields:=r.b.record_fields[v.members]
    for field in fields {
        typ:=r.b.field_text[cat(v.members,".",field.name)]
        if !strings.has_prefix(typ,"^") && !strings.has_prefix(typ,"[]") && !strings.has_prefix(typ,"[dynamic]") &&
           !strings.has_prefix(typ,"[^]") && typ!="string" && typ!="rawptr" { continue }
        if len(record.members)>=MEMORY_ASYNC_MEMBERS { record.members_limited=true; return }
        read:=cleanup_field_node(r,v.id,v.members,field.name,false)
        append(&record.members,Memory_Async_Member{arg,read,field.name})
    }
}

Memory_Async_State :: enum { Open, Completed, Overlap, Retired_Before_Handoff, Released_Twice }
memory_async_state_label :: proc(state:Memory_Async_State)->string {
    switch state {
    case .Open: return "Completion unproven"
    case .Completed: return "Completion established"
    case .Overlap: return "Possible lifetime overlap"
    case .Retired_Before_Handoff: return "Storage retired before handoff"
    case .Released_Twice: return "Worker and parent both release storage"
    }
    return ""
}
Memory_Async_Lifetime :: struct {
    state:Memory_Async_State, call,caller,argument,target,allocation,allocator:int,
    member,subject:string, handoff:Cleanup_Site, steps:[]Memory_Evidence_Step, limited,possible:bool,
}
Memory_Async_Use :: struct { step:Memory_Evidence_Step, guard:Cleanup_Predicate, frame,release:int }
Memory_Async_Access :: struct { using step:Memory_Evidence_Step, release:int }
Memory_Async_Activity :: struct { kind:Memory_Evidence_Kind, site:Cleanup_Site, frame:int, guard:Cleanup_Predicate, exact:bool, attempt:Cleanup_Predicate }
Memory_Async_Origin :: struct { value,frame,allocation:int, guard:Cleanup_Predicate, stack:int }
Memory_Async_Search :: struct {
    using query:Evidence_Search,
    allocation_values:map[int]int,
    accesses:map[int][dynamic]Memory_Async_Access,
    release_sites,resets_by_entry:map[int][dynamic]int,
    events:map[int][dynamic]Memory_Async_Event,
    allocations_by_entry:map[int][dynamic]int, fields_by_base:map[int][dynamic]int, event_tree,allocation_tree:map[int]bool, member:string,
    worker_allocation,uncertain_payload:bool, reset_cache:map[[2]int]Memory_Reset_Evidence,
    origin_cache:map[[5]int]Memory_Async_Origins,
    first_row:int,
    out:mem.Allocator,
}
Memory_Async_Origins :: struct { values:[]Memory_Async_Origin, open:bool }
// Identity follows aliases and matched actual/result edges. Keep the activation
// as part of the origin: the same allocating helper can run twice in one parent.
async_origins :: proc(s:^Memory_Async_Search,value,frame:int,site:Cleanup_Site)->(origins:[]Memory_Async_Origin,open:bool) {
    idx:=s.e.index
    if value==0 { return nil,true }
    key:=[5]int{value,frame,site.entry,site.order,int(site.guard)}
    if cached,ok:=s.origin_cache[key]; ok { return cached.values,cached.open }
    list:=[dynamic]Memory_Async_Origin{}
    evidence_start(&s.query,value,1,site.entry,site.order,frame,evidence_guard(&s.query,site.guard,frame))
    for head:=0;head<len(s.nodes) && !s.limited;head+=1 {
        n:=s.nodes[head]; v:=cleanup_fact_value(n.fact)
        if slot:=idx.async_stack_args[{s.frames[n.frame].call,v}]; slot!=0 {
            append(&list,Memory_Async_Origin{v,s.frames[n.frame].outer,-1,n.guard,slot}); continue
        }
        ai,allocated:=s.allocation_values[v]
        if !allocated { ai= -1 }
        if v in idx.async_handles || allocated || v in idx.proc_objects {
            append(&list,Memory_Async_Origin{v,n.frame,ai,n.guard,0}); continue
        }
        if idx.shared[v] || idx.fallback[v] { open=true; continue }
        if idx.uncertain_receiver[v] { open=true }
        incoming:=cleanup_edges(idx.backward,v)
        if len(incoming.arcs)==0 {
            append(&list,Memory_Async_Origin{v,n.frame,-1,n.guard,0}); continue
        }
        previous:=len(s.nodes); evidence_expand(&s.query,head,true)
        if len(s.nodes)==previous { open=true }
    }
    if !s.limited { s.origin_cache[key]={list[:],open} }
    return list[:],open || s.limited
}
// Only an access to the delivered argument establishes a consumer-side
// memory use. Evaluating a pointer for registration is a transfer.
async_consumer :: proc(s:^Memory_Async_Search,r:Cleanup_Indirect,arg,target,worker_frame:int,member:string)->[]Memory_Async_Use {
    idx:=s.e.index
    if arg>=len(r.args) { return nil }
    outgoing:=cleanup_edges(idx.forward,r.args[arg])
    formal:=0
    for arc in outgoing.arcs {
        edge:=cleanup_bound(outgoing,arc)
        if edge.evidence==0 { continue }
        step:=idx.evidence[edge.evidence-1]
        if step.call!=r.call || step.kind!=.Thread && step.kind!=.Callback { continue }
        if info,ok:=idx.release_params[edge.to]; ok && info==([2]int{target,arg}) { formal=edge.to; break }
    }
    if formal==0 { return nil }
    evidence_start(&s.query,formal,1,target,0,worker_frame,GUARD_TRUE)
    if member!="" {
        fields:=[dynamic]Evidence_Key{}
        for head:=0;head<len(s.nodes) && !s.limited;head+=1 {
            n:=s.nodes[head]; reads:=s.fields_by_base[cleanup_fact_value(n.fact)]
            for fi in reads {
                field:=idx.fields[fi]
                if field.name!=member || !evidence_in_entry(&s.query,n.key,field.entry) { continue }
                key:=n.key; key.fact=cleanup_fact(field.node,1); append(&fields,key)
            }
            evidence_expand(&s.query,head,false)
        }
        evidence_clear(&s.query.queue)
        for key in fields { evidence_enqueue(&s.query,key,-1) }
    }
    return async_access(s)
}
async_access :: proc(s:^Memory_Async_Search)->[]Memory_Async_Use {
    // Keep a witness for each independently feasible read or release. A read
    // on one arm cannot explain a release on the other arm.
    uses:=[dynamic]Memory_Async_Use{}
    covered:map[[2]int]Cleanup_Predicate
    for head:=0;head<len(s.nodes) && !s.limited;head+=1 {
        n:=s.nodes[head]; v:=cleanup_fact_value(n.fact)
        hits:=s.accesses[v]
        for hit in hits {
            if !evidence_in_entry(&s.query,n.key,hit.site.entry) || !evidence_in_order(n.key,hit.site,false) { continue }
            guard:=evidence_site_guard(&s.query,n.guard,hit.site,n.frame)
            key:=[2]int{int(hit.kind),hit.release}; seen,ok:=covered[key]
            if guard==GUARD_FALSE || ok && (guard==seen || cleanup_and(&s.conditions,guard,-seen)==GUARD_FALSE) { continue }
            covered[key]=cleanup_or(&s.conditions,guard,seen) if ok else guard
            step:=hit.step; step.call=s.frames[n.frame].call
            append(&uses,Memory_Async_Use{step,guard,n.frame,hit.release})
        }
        evidence_expand(&s.query,head,false)
    }
    return uses[:]
}

async_guard :: proc(s:^Memory_Async_Search,site:Cleanup_Site,frame:int)->Cleanup_Predicate {
    guard:=evidence_guard(&s.query,site.guard,frame)
    for f:=frame;f!=0;f=s.frames[f].outer {
        call:=s.frames[f]; guard=evidence_site_guard(&s.query,guard,s.e.index.call_sites[call.call],call.outer)
    }
    return guard
}
async_before :: proc(s:^Memory_Async_Search,a,b:Memory_Async_Activity)->bool {
    x:=Memory_Order_Hit{frame=a.frame,observation={site=a.site}}
    y:=Memory_Order_Hit{frame=b.frame,observation={site=b.site}}
    first,last,_:=memory_order_project(&s.query,x,y)
    return memory_runs_after(s.e.index,first,last)
}
// A conditional handle can refer to different launches on disjoint arms.
// Only the predicate under which this particular launch is selected can order it.
async_matches :: proc(s:^Memory_Async_Search,origins:[]Memory_Async_Origin,want:Memory_Async_Origin,open:bool)->(guard:Cleanup_Predicate,exact:bool) {
    guard=GUARD_FALSE
    other:=GUARD_FALSE
    for source in origins {
        if source.value==want.value && source.frame==want.frame { guard=cleanup_or(&s.conditions,guard,source.guard) }
        else { other=cleanup_or(&s.conditions,other,source.guard) }
    }
    exact=!open && cleanup_and(&s.conditions,guard,other)==GUARD_FALSE
    return
}
async_allocator :: proc(s:^Memory_Async_Search,origin:Memory_Async_Origin)->int {
    if origin.allocation<0 { return -1 }
    allocator:= -1; found:=false
    for x in s.e.overview.allocations[origin.allocation].outcomes {
        matched:=true; frame:=origin.frame
        for path:=x.path;path!=nil && frame!=0;path=path.outer {
            if s.frames[frame].call!=path.call { matched=false; break }
            frame=s.frames[frame].outer
        }
        if !matched { continue }
        if found && allocator!=x.allocator { return -1 }
        allocator=x.allocator; found=true
    }
    return allocator
}

// Enter only the synchronous invocations between successive evidence sites.
// Returning to an ancestor needs no new call step. The handoff itself opens
// the independent consumer activation.
async_step :: proc(s:^Memory_Async_Search,steps:^[dynamic]Memory_Evidence_Step,current:^int,dest:int,step:Memory_Evidence_Step) {
    left,right:=current^,dest
    incoming:=[dynamic]int{}
    for left!=right {
        if s.frames[left].depth>s.frames[right].depth { left=s.frames[left].outer; continue }
        append(&incoming,s.frames[right].call); right=s.frames[right].outer
    }
    for i:=len(incoming)-1;i>=0;i-=1 {
        call:=incoming[i]; append(steps,Memory_Evidence_Step{.Argument,s.e.index.call_sites[call],call})
    }
    append(steps,step); current^=dest
}
async_emit :: proc(s:^Memory_Async_Search,r:Cleanup_Indirect,arg,target,frame:int,origin:Memory_Async_Origin,
    stack:int,use:Memory_Async_Use,retire:Memory_Async_Activity,events:[]Memory_Async_Activity,
    state:Memory_Async_State,limited:=false) {
    idx:=s.e.index; o:=s.e.overview; launch:=idx.call_sites[r.call]
    steps:=[dynamic]Memory_Evidence_Step{}
    allocator:=async_allocator(s,origin)
    current:=0
    storage:=Memory_Evidence_Step{}
    if stack!=0 {
        storage={.Assignment,idx.async_stack[stack].declaration,s.frames[origin.frame].call}
    } else if origin.allocation>=0 {
        storage={.Allocation,idx.allocations[origin.allocation].site,s.frames[origin.frame].call}
    }
    if !s.worker_allocation && storage.site.source.file!="" { async_step(s,&steps,&current,origin.frame,storage) }
    retirement:=Memory_Evidence_Step{retire.kind,retire.site,r.call}
    before:=state==.Retired_Before_Handoff
    if before { async_step(s,&steps,&current,retire.frame,retirement) }
    if arg>=0 && arg<len(r.copies) { async_step(s,&steps,&current,frame,{.Payload_Copy,r.copies[arg],r.call}) }
    async_step(s,&steps,&current,frame,{.Thread if r.mode==.Thread else .Callback,launch,r.call})
    if use.step.site.source.file!="" {
        current=evidence_frame(&s.query,frame,r.call)
        if s.worker_allocation { async_step(s,&steps,&current,origin.frame,storage) }
        async_step(s,&steps,&current,use.frame,use.step)
        current=frame
    }
    after:=retire.site.source.file!="" && !before
    for event in events {
        if after && async_before(s,retire,event) {
            async_step(s,&steps,&current,retire.frame,retirement); after=false
        }
        async_step(s,&steps,&current,event.frame,{event.kind,event.site,r.call})
    }
    if after { async_step(s,&steps,&current,retire.frame,retirement) }
    subject:=""
    if origin.allocation>=0 { subject=idx.allocations[origin.allocation].site.label }
    if stack!=0 { subject=idx.async_stack[stack].declaration.label }
    row:=Memory_Async_Lifetime{subject=subject,state=state,call=r.call,caller=s.frames[frame].call,argument=arg,target=target,
        allocation=origin.allocation,allocator=allocator,member=s.member,handoff=launch,steps=steps[:],limited=limited}
    row.possible=state==.Overlap || retire.site.source.file!="" &&
        (!retire.exact || s.uncertain_payload || origin.guard!=GUARD_TRUE || use.step.kind==.Opaque_Call || use.guard!=GUARD_TRUE || retire.guard!=GUARD_TRUE)
    for previous in o.async_lifetimes[s.first_row:] {
        if previous.state==state && previous.argument==arg && previous.target==target && previous.allocator==allocator &&
           previous.allocation==row.allocation && previous.member==row.member && previous.limited==limited &&
           previous.possible==row.possible && slice.equal(previous.steps,row.steps) { return }
    }
    row.steps=slice.clone(row.steps,s.out)
    index:=len(o.async_lifetimes); append(&o.async_lifetimes,row)
    if state==.Overlap || state==.Retired_Before_Handoff || state==.Released_Twice {
        append(&o.warnings,Memory_Warning{kind=.Async_Lifetime,async_row=index,site=retire.site,related=launch,has_related=true,
            possible=row.possible,allocation=origin.allocation,allocator=allocator,owner= -1})
    }
}
async_wait_evidence :: proc(s:^Memory_Async_Search,events:[]Memory_Async_Activity,path:Cleanup_Predicate,retire:Memory_Async_Activity,completed:bool)->[]Memory_Async_Activity {
    result:=[dynamic]Memory_Async_Activity{}
    for event in events {
        if cleanup_and(&s.conditions,path,event.attempt)==GUARD_FALSE { continue }
        step:=event
        if event.kind==.Completion || event.kind==.Completion_Check {
            if completed && !async_before(s,event,retire) { continue }
            step.kind=.Completion if event.exact && cleanup_and(&s.conditions,path,-event.guard)==GUARD_FALSE else .Completion_Check
        }
        append(&result,step)
    }
    return result[:]
}
// Parameter-release summaries locate a candidate call. Compare the wait with
// the concrete free inside that call, where the two operations have an order.
async_release_sites :: proc(s:^Memory_Async_Search,ri,frame,allocator,depth:int,guard:Cleanup_Predicate,exact:bool,out:^[dynamic]Memory_Async_Activity)->(partial:bool) {
    idx:=s.e.index; release:=idx.releases[ri]; site:=release.site; site.guard=release.guard
    active:=cleanup_and(&s.conditions,guard,async_guard(s,site,frame))
    if active==GUARD_FALSE { return }
    effect:=s.e.overview.release_effects[ri]
    if allocator>=0 {
        if specific,ok:=s.e.overview.allocators[allocator].effects[ri]; ok { effect=specific }
    }
    if effect==.Rejected || effect==.Mismatch { return }
    links:=idx.release_sources[ri]
    if len(links)==0 {
        append(out,Memory_Async_Activity{.Release,site,frame,active,exact && effect==.Effective,GUARD_TRUE})
        return
    }
    for link in links {
        if depth>=MEMORY_ASYNC_DEPTH || !evidence_charge(&s.query) { return true }
        call,child_release:=link[0],link[1]
        child:=evidence_frame(&s.query,frame,call); if child<0 { return true }
        selected:=active
        if test,ok:=idx.target_selection[{call,idx.releases[child_release].site.entry}]; ok {
            selected=cleanup_and(&s.conditions,selected,evidence_guard(&s.query,test,frame))
        }
        if async_release_sites(s,child_release,child,allocator,depth+1,selected,exact,out) { partial=true }
    }
    return
}
async_inspect :: proc(s:^Memory_Async_Search,r:Cleanup_Indirect,arg,target,frame:int,use:Memory_Async_Use,origin:Memory_Async_Origin,stack:int) {
    idx:=s.e.index
    use:=use
    if use.release!=0 {
        allocator:=async_allocator(s,origin)
        if allocator>=0 {
            effect,ok:=s.e.overview.allocators[allocator].effects[use.release-1]
            if ok && (effect==.Rejected || effect==.Mismatch) { use.step={} }
        }
    }
    consumer:=use.step
    launch:=idx.call_sites[r.call]
    handed:=Memory_Async_Activity{site=launch,frame=frame,guard=async_guard(s,launch,frame)}
    if success,ok:=idx.async_handles[r.call]; ok {
        handed.guard=cleanup_and(&s.conditions,handed.guard,evidence_guard(&s.query,success,frame))
    }
    events,retired:[dynamic]Memory_Async_Activity
    partial:=false
    entry:=launch.entry; f:=frame
    for {
        Scope :: struct { entry,frame,depth:int, exact:bool }
        scopes:=[dynamic]Scope{}; append(&scopes,Scope{entry,f,0,true})
        for head:=0;head<len(scopes) && !s.limited;head+=1 {
            scope:=scopes[head]
            if r.mode==.Thread && r.call in idx.async_handles {
                tests:=idx.async_non_nil[scope.entry]
                for test in tests {
                    roots,open:=async_origins(s,test.handle,scope.frame,test.site)
                    selected,exact:=async_matches(s,roots,{value=r.call,frame=frame},open)
                    if exact && selected!=GUARD_FALSE {
                        nonnil:=evidence_guard(&s.query,test.nonnil,scope.frame)
                        handed.guard=cleanup_and(&s.conditions,handed.guard,cleanup_or(&s.conditions,-selected,nonnil))
                    }
                }
            }
            local:=s.events[scope.entry]
            for event in local {
                if (event.kind==.Remove_Watch)!=r.watch || r.mode==.Callback && !r.watch { continue }
                origins,open:=async_origins(s,event.handle,scope.frame,event.site)
                want:=Memory_Async_Origin{value=r.call,frame=frame}
                if r.watch { want=origin }
                selected,exact:=async_matches(s,origins,want,open)
                if selected==GUARD_FALSE { continue }
                // A join outside a widened loop can identify its final handle,
                // but cannot cover every execution represented by the 3+ launch.
                first,last,common:=memory_order_project(&s.query,{frame=frame,observation={site=launch}},
                                                           {frame=scope.frame,observation={site=event.site}})
                for visit:=idx.paths[first.path].iteration;visit!=0;visit=idx.iterations[visit].loop.parent {
                    if !idx.iterations[visit].summary { continue }
                    same:=false
                    for j:=idx.paths[last.path].iteration;j!=0;j=idx.iterations[j].loop.parent { if visit==j { same=true; break } }
                    if !same { exact=false }
                }
                local:=launch
                for j:=frame;j!=common;j=s.frames[j].outer {
                    for visit:=idx.paths[local.path].iteration;visit!=0;visit=idx.iterations[visit].loop.parent {
                        if idx.iterations[visit].summary { exact=false }
                    }
                    local=idx.call_sites[s.frames[j].call]
                }
                if r.watch {
                    choices,cb_open:=async_origins(s,event.callback,scope.frame,event.site)
                    found:=false
                    for choice in choices { if t,ok:=idx.proc_objects[choice.value]; ok && t==target { found=true } }
                    if !found { continue }
                    exact=exact && !cb_open && len(choices)==1
                }
                attempt:=cleanup_and(&s.conditions,selected,async_guard(s,event.site,scope.frame))
                kind:=Memory_Evidence_Kind.Cancellation if event.kind==.Cancel || event.kind==.Remove_Watch else .Completion_Check if event.kind==.Done else .Completion
                item:=Memory_Async_Activity{kind,event.site,scope.frame,GUARD_TRUE,exact && scope.exact,attempt}
                if !async_before(s,handed,item) || cleanup_and(&s.conditions,attempt,handed.guard)==GUARD_FALSE { continue }
                if kind!=.Cancellation {
                    joinable:=evidence_guard(&s.query,r.joinable,frame)
                    invalid:=cleanup_and(&s.conditions,attempt,-joinable)
                    if invalid!=GUARD_FALSE {
                        wait:=item; wait.kind=.Invalid_Wait; wait.attempt=invalid
                        append(&events,wait)
                    }
                    item.attempt=cleanup_and(&s.conditions,attempt,joinable)
                    if item.attempt==GUARD_FALSE { continue }
                }
                item.guard=cleanup_and(&s.conditions,item.attempt,evidence_guard(&s.query,event.success,scope.frame))
                append(&events,item)
            }
            calls:=idx.entry_calls[scope.entry]
            for call in calls {
                if s.e.modes[call]!=.Call { continue }
                possible:=idx.call_targets[call]
                for dest in possible {
                    if !s.event_tree[dest] { continue }
                    child:=evidence_frame(&s.query,scope.frame,call)
                    if child<0 { break }
                    ancestor:=false
                    for it:=frame;it!=0;it=s.frames[it].outer { if it==child { ancestor=true; break } }
                    if ancestor { continue }
                    if scope.depth>=MEMORY_ASYNC_DEPTH || len(scopes)>=MEMORY_ASYNC_CONTEXTS { partial=true; continue }
                    append(&scopes,Scope{dest,child,scope.depth+1,scope.exact && len(possible)==1})
                }
            }
        }
        if stack==0 && origin.value!=0 {
            allocator:=async_allocator(s,origin)
            releases:=s.release_sites[entry]
            for ri in releases {
                rel:=idx.releases[ri]
                origins,open:=async_origins(s,rel.value,f,rel.site)
                selected,exact:=async_matches(s,origins,origin,open)
                if selected==GUARD_FALSE { continue }
                if async_release_sites(s,ri,f,allocator,0,selected,exact,&retired) { partial=true }
            }
            if origin.allocation>=0 {
                resets:=s.resets_by_entry[entry]
                for ri in resets {
                    reset:=idx.resets[ri]
                    frames:=[dynamic]int{}
                    if reset.site.entry==entry { append(&frames,f) }
                    for projection in reset.callers {
                        if idx.call_sites[projection.call].entry==entry && s.e.modes[projection.call]==.Call {
                            rf:=evidence_frame(&s.query,f,projection.call)
                            if rf>=0 { append(&frames,rf) }
                        }
                    }
                    if len(frames)==0 { continue }
                    key:=[2]int{origin.allocation,allocator}
                    evidence,ok:=s.reset_cache[key]
                    if !ok {
                        evidence=memory_reset_evidence(idx,s.e.overview,{.Allocation,origin.allocation},allocator)
                        s.reset_cache[key]=evidence
                    }
                    partial=partial || evidence.limited
                    confirmed:=slice.contains(evidence.confirmed[:],ri)
                    if confirmed || slice.contains(evidence.possible[:],ri) {
                        for rf in frames { append(&retired,Memory_Async_Activity{.Reset,reset.site,rf,async_guard(s,reset.site,rf),confirmed,GUARD_TRUE}) }
                    }
                }
            }
        } else if stack!=0 && f==origin.frame {
            ends:=idx.scope_ends[idx.async_stack[stack].scope]
            for site in ends { append(&retired,Memory_Async_Activity{.Scope_End,site,f,async_guard(s,site,f),true,GUARD_TRUE}) }
        }
        if f==0 || s.limited { break }
        entry=idx.call_sites[s.frames[f].call].entry; f=s.frames[f].outer
    }
    if s.limited || s.conditions.limited {
        s.limited=true
        async_emit(s,r,arg,target,frame,origin,stack,use,{},nil,.Open,true)
        return
    }
    if handed.guard==GUARD_FALSE { return }
    // Discovery visits different procedures independently of their execution
    // order. Project waits onto the parent before emitting their graph steps.
    for i in 1..<len(events) {
        for j:=i;j>0 && async_before(s,events[j],events[j-1]);j-=1 { events[j],events[j-1]=events[j-1],events[j] }
    }
    reported:=false
    for item in retired {
        active:=cleanup_and(&s.conditions,handed.guard,item.guard)
        active=cleanup_and(&s.conditions,active,use.guard)
        if origin.value!=0 { active=cleanup_and(&s.conditions,active,origin.guard) }
        if active==GUARD_FALSE { continue }
        before:=async_before(s,item,handed)
        if s.worker_allocation && before { continue }
        if !before && !async_before(s,handed,item) { continue }
        if consumer.site.source.file=="" { continue }
        coverage:=GUARD_FALSE
        for event in events {
            if (event.kind==.Completion || event.kind==.Completion_Check) && event.exact && async_before(s,event,item) {
                coverage=cleanup_or(&s.conditions,coverage,event.guard)
            }
        }
        if before || item.kind==.Release && consumer.kind==.Release {
            state:=Memory_Async_State.Retired_Before_Handoff if before else .Released_Twice
            relevant:=async_wait_evidence(s,events[:],active,item,false)
            async_emit(s,r,arg,target,frame,origin,stack,use,item,relevant,state,partial || s.limited)
        } else {
            for completed in ([2]bool{true,false}) {
                path:=cleanup_and(&s.conditions,active,coverage if completed else -coverage)
                if path==GUARD_FALSE { continue }
                relevant:=async_wait_evidence(s,events[:],path,item,completed)
                async_emit(s,r,arg,target,frame,origin,stack,use,item,relevant,.Completed if completed else .Overlap,partial || s.limited)
            }
        }
        reported=true
    }
    if !s.limited && !s.worker_allocation && !reported && (partial || frame==0 || len(events)>0 || origin.frame!=frame && origin.allocation>=0) {
        covered:=GUARD_FALSE
        for event in events { if (event.kind==.Completion || event.kind==.Completion_Check) && event.exact { covered=cleanup_or(&s.conditions,covered,event.guard) } }
        done:=cleanup_and(&s.conditions,handed.guard,-covered)==GUARD_FALSE
        relevant:=async_wait_evidence(s,events[:],handed.guard,{},false)
        async_emit(s,r,arg,target,frame,origin,stack,use,{},relevant,.Completed if done else .Open,partial || s.limited)
    }
}

// Inspect allocations in the worker and its synchronous helpers in the
// allocator context of this launch. Nested launches have their own query.
async_worker_allocations :: proc(s:^Memory_Async_Search,r:Cleanup_Indirect,target,parent,worker:int)->(partial:bool) {
    if !s.allocation_tree[target] { return }
    idx:=s.e.index; o:=s.e.overview
    Scope :: struct { entry,frame,depth:int }
    scopes:=[dynamic]Scope{}; append(&scopes,Scope{target,worker,0})
    for head:=0;head<len(scopes) && !s.limited;head+=1 {
        scope:=scopes[head]
        local:=s.allocations_by_entry[scope.entry]
        for ai in local {
            a:=idx.allocations[ai]
            origin:=Memory_Async_Origin{a.value,scope.frame,ai,async_guard(s,a.site,scope.frame),0}
            allocator:=async_allocator(s,origin)
            if allocator<0 || len(o.allocators[allocator].resets)==0 { continue }
            evidence_start(&s.query,a.value,1,scope.entry,a.site.order,scope.frame,origin.guard)
            for use in async_access(s) {
                if s.limited { break }
                async_inspect(s,r,-1,target,parent,use,origin,0)
            }
        }
        calls:=idx.entry_calls[scope.entry]
        for call in calls {
            if s.e.modes[call]!=.Call { continue }
            targets:=idx.call_targets[call]
            for dest in targets {
                if !s.allocation_tree[dest] { continue }
                if scope.depth>=MEMORY_ASYNC_DEPTH || len(scopes)>=MEMORY_ASYNC_CONTEXTS { partial=true; continue }
                child:=evidence_frame(&s.query,scope.frame,call)
                if child<0 { return true }
                append(&scopes,Scope{dest,child,scope.depth+1})
            }
        }
    }
    return
}

MEMORY_ASYNC_MEMBERS :: 64
MEMORY_ASYNC_CONTEXTS :: 32
MEMORY_ASYNC_DEPTH :: 4
memory_async_lifetimes :: proc(idx:^Cleanup_Index,o:^Memory_Overview,out:mem.Allocator,callers:map[int][dynamic]int) {
    o.async_lifetimes.allocator=out
    // No worker or callback can consume the access indexes without a launch.
    has_launch:=false
    for r in idx.indirect {
        if r.mode!=.Call && !r.inline_callback && r.reason!=.Missing_Callback_Contract { has_launch=true; break }
    }
    if !has_launch { return }
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    lookup:=Memory_Evidence_Index{index=idx,overview=o}
    s:=Memory_Async_Search{out=out}; s.e=&lookup; s.closed=true; s.identity_only=true
    for a,i in idx.allocations {
        if a.grows_existing { continue }
        s.allocation_values[a.value]=i
        resettable:=false
        for outcome in o.allocations[i].outcomes {
            if outcome.allocator>=0 && len(o.allocators[outcome.allocator].resets)>0 { resettable=true; break }
        }
        if !resettable { continue }
        s.allocation_tree[a.site.entry]=true
        rows:=s.allocations_by_entry[a.site.entry]; append(&rows,i); s.allocations_by_entry[a.site.entry]=rows
    }
    for r,i in idx.releases {
        rows:=s.release_sites[r.site.entry]; append(&rows,i); s.release_sites[r.site.entry]=rows
        if r.through!=0 || o.release_effects[i]==.Rejected || o.release_effects[i]==.Mismatch { continue }
        uses:=s.accesses[r.value]; append(&uses,Memory_Async_Access{{.Release,r.site,0},i+1}); s.accesses[r.value]=uses
    }
    for u in idx.dereferences { uses:=s.accesses[u.value]; append(&uses,Memory_Async_Access{{.Use,u.site,0},0}); s.accesses[u.value]=uses }
    for u in idx.reads {
        if !u.unknown && u.kind!=.Backing { continue }
        uses:=s.accesses[u.value]; append(&uses,Memory_Async_Access{{.Opaque_Call if u.unknown else .Use,u.site,0},0}); s.accesses[u.value]=uses
    }
    for field,i in idx.fields { if !field.write { rows:=s.fields_by_base[field.base]; append(&rows,i); s.fields_by_base[field.base]=rows } }
    for event in idx.async_events { s.event_tree[event.site.entry]=true; rows:=s.events[event.site.entry]; append(&rows,event); s.events[event.site.entry]=rows }
    for r in idx.indirect { lookup.modes[r.call]=.Call if r.inline_callback else r.mode }
    for call,targets in idx.call_targets { for target in targets { lookup.targets[{call,target}]=true } }
    // Keep each reset once per procedure. The candidate loop below still
    // enumerates all individual caller projections in their original order.
    for reset,ri in idx.resets {
        _,local,_,_:=map_entry(&s.resets_by_entry,reset.site.entry)
        append(local,ri)
        for projection in reset.callers {
            if lookup.modes[projection.call]!=.Call { continue }
            entry:=idx.call_sites[projection.call].entry
            _,rows,_,_:=map_entry(&s.resets_by_entry,entry)
            if len(rows^)==0 || rows^[len(rows^)-1]!=ri { append(rows,ri) }
        }
    }
    for table in ([2]^map[int]bool{&s.event_tree,&s.allocation_tree}) {
        active:=[dynamic]int{}
        for entry in table^ { append(&active,entry) }
        for head:=0;head<len(active);head+=1 {
            incoming:=callers[active[head]]
            for call in incoming {
                entry:=idx.call_sites[call].entry
                if lookup.modes[call]==.Call && !table^[entry] { table^[entry]=true; append(&active,entry) }
            }
        }
    }
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    for r in idx.indirect {
        if r.mode==.Call || r.inline_callback || r.reason==.Missing_Callback_Contract { continue }
        if cleanup_stopping(idx) { return }
        mem.dynamic_arena_reset(&scratch)
        q:=Memory_Evidence{}
        s.query={e=&lookup,result=&q,budget=MEMORY_ORDER_WORK_LIMIT,identity_only=true,closed=true}
        order:=Memory_Order_Search{}; s.ordered=&order
        s.conditions.work=&q.work; s.conditions.work_limit=s.budget
        s.first_row=len(o.async_lifetimes)
        s.reset_cache=nil; s.origin_cache=nil
        append(&s.frames,Evidence_Frame{})
        launch:=idx.call_sites[r.call]
        Span :: struct { entry:int, calls:[MEMORY_ASYNC_DEPTH]int, depth:int }
        contexts:=[dynamic]Span{}; append(&contexts,Span{entry=launch.entry})
        targets:=idx.call_targets[r.call]
        subjects:=[dynamic]Memory_Async_Member{}
        for arg in 0..<max(1,len(r.args)) {
            value:=r.args[arg] if arg<len(r.args) else 0
            if arg<len(r.arg_backing) && r.arg_backing[arg]!=0 { value=r.arg_backing[arg] }
            append(&subjects,Memory_Async_Member{arg,value,""})
        }
        append(&subjects,..r.members[:])
        limited:=r.members_limited
        for span in 0..<MEMORY_ASYNC_CONTEXTS {
            if span>=len(contexts) || s.limited { break }
            ctx:=contexts[span]; frame:=0
            for j:=ctx.depth-1;j>=0;j-=1 { frame=evidence_frame(&s.query,frame,ctx.calls[j]) }
            wf:=evidence_frame(&s.query,frame,r.call)
            if wf<0 { break }
            for sub in subjects {
                if s.limited { break }
                s.member=sub.name
                for target in targets {
                    if s.limited { break }
                    uses:=async_consumer(&s,r,sub.arg,target,wf,sub.name)
                    no_access:=[1]Memory_Async_Use{{guard=GUARD_TRUE}}
                    if len(uses)==0 {
                        if sub.name!="" { continue }
                        uses=no_access[:]
                    }
                    roots,open:=async_origins(&s,sub.value,frame,launch)
                    slot:=0 if sub.name!="" || sub.arg>=len(r.arg_stack) else r.arg_stack[sub.arg]
                    empty:=[1]Memory_Async_Origin{{sub.value,frame,-1,GUARD_TRUE,slot}}
                    if len(roots)==0 || slot!=0 { roots=empty[:] }
                    for root in roots {
                        if s.limited { break }
                        _,exact:=async_matches(&s,roots,root,open)
                        s.uncertain_payload=slot==0 && !exact
                        for use in uses {
                            if s.limited { break }
                            async_inspect(&s,r,sub.arg,target,frame,use,root,root.stack)
                        }
                    }
                    s.uncertain_payload=false
                }
                if len(targets)==0 && span==0 && sub.name=="" {
                    async_emit(&s,r,sub.arg,-1,frame,{allocation= -1},0,{},{},nil,.Open)
                }
            }
            // Only a shared allocator can let a parent reset storage created
            // inside the worker. The allocator outcome includes the launch frame.
            if r.mode==.Thread {
                s.member=""; s.worker_allocation=true
                for target in targets {
                    if async_worker_allocations(&s,r,target,frame,wf) { limited=true }
                }
                s.worker_allocation=false
            }
            incoming:=callers[ctx.entry]
            for call in incoming {
                if lookup.modes[call]!=.Call { continue }
                if ctx.depth>=MEMORY_ASYNC_DEPTH || len(contexts)>=MEMORY_ASYNC_CONTEXTS { limited=true; break }
                next:=ctx; next.entry=idx.call_sites[call].entry; next.calls[next.depth]=call; next.depth+=1; append(&contexts,next)
            }
        }
        if limited || s.limited || s.conditions.limited {
            s.member=""
            async_emit(&s,r,-1,-1,0,{allocation= -1},0,{},{},nil,.Open,true)
        }
    }
}
