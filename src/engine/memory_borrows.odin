package engine

import "core:mem"
import "core:slice"

Memory_Borrow_State :: enum { Observed, Unknown, Released, Reset, Scope_End, May_Move, Map_Slot }
Memory_Borrow :: struct {
    state:Memory_Borrow_State,
    use,owner:Cleanup_Site,
    allocation,allocator,call:int,
    possible,limited,uncertain_offset:bool,
    steps:[]Memory_Evidence_Step,
}
memory_borrow_label :: proc(state:Memory_Borrow_State)->string {
    switch state {
    case .Observed: return "No invalidation traced before use"
    case .Unknown: return "Backing storage unresolved"
    case .Released: return "Use after backing release"
    case .Reset: return "Use after allocator reset"
    case .Scope_End: return "Use after local storage ended"
    case .May_Move: return "Backing may have moved"
    case .Map_Slot: return "Map slot may refer to a different entry"
    }
    return ""
}

memory_borrow_detail :: proc(b:Memory_Borrow)->string {
    if b.limited { return "The backing search reached its limit. The path shows the steps traced from the access." }
    if b.uncertain_offset { return "The address derives from this owner. The offset may be outside its storage." }
    if b.state==.Unknown { return "No source-visible owner could be established for this address." }
    if b.state==.Map_Slot { return "A map mutation can move entries between slots even when the table has spare capacity." }
    if b.state==.May_Move { return "Growth or compaction can relocate the backing. The allocator can also resize in place." }
    if b.possible { return "This path depends on which branch or backing reaches the access." }
    return ""
}

Borrow_Warning_Key :: struct { entry,offset,path,release_entry,release_order,call:int }
borrow_warning_key :: proc(w:Memory_Warning)->Borrow_Warning_Key {
    return {w.site.entry,w.site.source.offset,w.site.path,w.related.entry,w.related.order,w.ordered_call}
}
Borrow_Observation :: struct { link:int, site:Cleanup_Site }
Borrow_Search :: struct {
    idx:^Cleanup_Index, overview:^Memory_Overview, out:mem.Allocator,
    alloc:map[int]int, releases:map[int][dynamic]int,
    warnings:map[Borrow_Warning_Key]int,
    callers:map[int][dynamic]int,
    selected_call:int,
    use:Cleanup_Access,
    chain:[dynamic]Memory_Evidence_Step,
    calls,result_values:[dynamic]int,
    bindings:map[Cleanup_Predicate]Cleanup_Predicate,
    work:int, truncated,uncertain_offset:bool,
}
BORROW_PATH_LIMIT :: 64
BORROW_WORK_LIMIT :: 256

borrow_charge :: proc(s:^Borrow_Search)->bool {
    if s.truncated { return false }
    if s.work<BORROW_WORK_LIMIT && len(s.chain)<BORROW_PATH_LIMIT {
        s.work+=1
        return true
    }
    s.truncated=true
    steps:=make([dynamic]Memory_Evidence_Step,0,len(s.chain)+1,s.out)
    for i:=len(s.chain)-1;i>=0;i-=1 { append(&steps,s.chain[i]) }
    append(&steps,Memory_Evidence_Step{.Use,s.use.site,s.selected_call})
    append(&s.overview.borrows,Memory_Borrow{state=.Unknown,use=s.use.site,allocation= -1,allocator= -1,
        call=s.selected_call,limited=true,steps=steps[:]})
    return false
}

borrow_bound_guard :: proc(s:^Borrow_Search,guard:Cleanup_Predicate)->Cleanup_Predicate {
    selected:=guard
    for i:=len(s.calls)-1;i>=0 && abs(selected)>1;i-=1 {
        clear(&s.bindings)
        selected=cleanup_bind_guard(&s.idx.conditions,s.idx.boolean_args,selected,s.calls[i],&s.bindings)
    }
    return selected
}

borrow_path :: proc(s:^Borrow_Search,id:int,guard:Cleanup_Predicate) {
    if guard==GUARD_FALSE || s.truncated { return }
    if !borrow_charge(s) { return }
    idx:=s.idx; node:=idx.backing_borrows[id-1]
    previous:=s.uncertain_offset; defer { s.uncertain_offset=previous }; s.uncertain_offset=previous || node.uncertain_offset
    if node.alternatives[0]!=0 {
        for child,i in node.alternatives { borrow_path(s,child,cleanup_and(&idx.conditions,guard,borrow_bound_guard(s,node.guards[i]))) }
        return
    }
    count:=len(s.chain); defer resize(&s.chain,count)
    if node.site.source.file!="" { append(&s.chain,Memory_Evidence_Step{.Backing_Borrow,node.site,0}) }
    if node.binding!=0 { append(&s.chain,idx.evidence[node.binding-1]) }
    if node.parent!=0 { borrow_path(s,node.parent,guard); return }
    borrow_source(s,node,guard)
}

borrow_input :: proc(s:^Borrow_Search,input:Borrow_Input,guard:Cleanup_Predicate) {
    if guard==GUARD_FALSE || s.truncated { return }
    if !borrow_charge(s) { return }
    if input.link!=0 { borrow_path(s,input.link,guard) }
    else { borrow_source(s,Borrow_Link{storage=input.storage},guard) }
}

borrow_source :: proc(s:^Borrow_Search,node:Borrow_Link,guard:Cleanup_Predicate) {
    idx:=s.idx
    count:=len(s.chain); defer resize(&s.chain,count)
    if len(s.calls)>0 {
        call:=s.calls[len(s.calls)-1]
        if input,matched:=idx.borrow_args[{call,node.storage}]; matched {
            append(&s.chain,Memory_Evidence_Step{.Argument,idx.call_sites[call],call})
            pop(&s.calls); borrow_input(s,input,guard); append(&s.calls,call)
            return
        }
    }
    if len(s.calls)==0 && idx.borrow_formals[node.storage] && s.selected_call==0 {
        callers:=s.callers[node.storage]
        for call in callers {
            input:=idx.borrow_args[{call,node.storage}]
            append(&s.chain,Memory_Evidence_Step{.Argument,idx.call_sites[call],call})
            clear(&s.bindings)
            in_callee:=cleanup_and(&idx.conditions,s.use.site.guard,guard)
            bound:=cleanup_bind_guard(&idx.conditions,idx.boolean_args,in_callee,call,&s.bindings)
            selected:=cleanup_and(&idx.conditions,idx.call_sites[call].guard,bound)
            s.selected_call=call; borrow_input(s,input,selected); s.selected_call=0
            resize(&s.chain,count)
            if s.truncated { break }
        }
        if len(callers)>0 { return }
    }
    if result,ok:=idx.borrow_calls[node.storage]; ok {
        returns:=idx.borrow_returns[result.result]; call:=result.call
        if len(returns)>0 {
            append(&s.calls,call); defer pop(&s.calls)
            append(&s.result_values,node.storage); defer pop(&s.result_values)
            for ret in returns {
                selected:=borrow_bound_guard(s,ret.site.guard)
                append(&s.chain,Memory_Evidence_Step{.Result,idx.call_sites[call],call},Memory_Evidence_Step{.Return,ret.site,call})
                borrow_input(s,ret.input,cleanup_and(&idx.conditions,guard,selected))
                resize(&s.chain,count)
                if s.truncated { break }
            }
            return
        }
    }
    borrow_outcome(s,node,guard)
}

borrow_outcome :: proc(s:^Borrow_Search,root:Borrow_Link,branch:Cleanup_Predicate) {
    idx:=s.idx; use:=s.use.site
    row:=Memory_Borrow{state=.Unknown,use=use,allocation= -1,allocator= -1,call=s.selected_call,uncertain_offset=s.uncertain_offset}
    real_borrow:=false
    for step in s.chain { if step.kind==.Backing_Borrow { real_borrow=true; break } }
    if !real_borrow { return } // an owned pointer result has its own allocation trace
    row.possible=s.uncertain_offset || cleanup_and(&idx.conditions,use.guard,-branch)!=GUARD_FALSE
    storage:=root.storage
    if v,ok:=idx.field_origin[storage]; ok { storage=v }
    if ai,ok:=s.alloc[storage]; ok && !root.unknown {
        row.allocation=ai; row.owner=idx.allocations[ai].site; row.state=.Observed
        if row.call==0 {
            for step in s.chain { if step.kind==.Result { row.call=step.call; break } }
        }
        cases:=s.overview.allocations[ai].outcomes
        has_call:=false
        for x in cases { if x.call==row.call { has_call=true; break } }
        first:=true
        for x in cases {
            if has_call && x.call!=row.call { continue }
            if first { row.allocator=x.allocator; first=false }
            else if x.allocator!=row.allocator { row.allocator= -1; break }
        }
    }
    if literal,ok:=idx.static_storage[storage]; ok { row.owner=literal; row.state=.Observed }
    if local,ok:=idx.async_stack[root.local]; ok {
        row.owner=local.declaration; row.state=.Observed
    }
    retirement:=Memory_Evidence_Step{}
    effect_guard:=GUARD_TRUE
    consider :: proc(s:^Borrow_Search,row:^Memory_Borrow,step:^Memory_Evidence_Step,active:^Cleanup_Predicate,
                     branch,guard:Cleanup_Predicate,site:Cleanup_Site,kind:Memory_Evidence_Kind,state:Memory_Borrow_State,possible:bool) {
        c:=&s.idx.conditions; use:=s.use.site
        later:=use
        if site.entry!=use.entry {
            if s.selected_call!=0 { later=s.idx.call_sites[s.selected_call] }
            for step in s.chain {
                if (step.kind==.Return || step.kind==.Argument) && step.site.entry==site.entry { later=step.site; break }
            }
        }
        if !memory_runs_after(s.idx,site,later) || cleanup_and(c,use.guard,cleanup_and(c,branch,guard))==GUARD_FALSE { return }
        uncertain:=possible || s.uncertain_offset || cleanup_and(c,use.guard,-cleanup_and(c,guard,branch))!=GUARD_FALSE
        if step.site.source.file!="" && (!row.possible && uncertain || row.possible==uncertain && step.site.order<site.order) { return }
        row.state=state; row.possible=uncertain; step^={kind,site,0}; active^=guard
    }
    check_releases :: proc(s:^Borrow_Search,row:^Memory_Borrow,retirement:^Memory_Evidence_Step,effect_guard:^Cleanup_Predicate,storage:int,branch:Cleanup_Predicate) {
        idx:=s.idx
        available:=s.releases[storage]
        for ri in available {
            if !borrow_charge(s) { return }
            r:=idx.releases[ri]; effect:=s.overview.release_effects[ri]
            if row.allocator>=0 { if specific,ok:=s.overview.allocators[row.allocator].effects[ri]; ok { effect=specific } }
            if effect==.Rejected || effect==.Mismatch { continue }
            consider(s,row,retirement,effect_guard,branch,r.guard,r.site,.Release,.Released,effect==.Possible)
        }
    }
    check_releases(s,&row,&retirement,&effect_guard,storage,branch)
    for value in s.result_values {
        if value!=storage { check_releases(s,&row,&retirement,&effect_guard,value,branch) }
    }
    if row.allocation>=0 {
        a:=idx.allocations[row.allocation]; arena:=a.arena; created:=a.site
        // Compare a reset in each owning call frame with the allocator bound
        // at that invocation. A sibling call may have supplied another arena.
        frame:=len(s.chain)
        for {
            resets:=idx.retirements[created.entry]
            for reset in resets {
                if !borrow_charge(s) { return }
                if allocator_storage(idx,arena)!=reset.arena || !memory_runs_after(idx,created,reset.site) || reset.scoped && created.order<=reset.since { continue }
                if reset.default_temp_only && (row.allocator<0 || s.overview.allocators[row.allocator].kind!=.Temp) { continue }
                consider(s,&row,&retirement,&effect_guard,branch,reset.site.guard,reset.site,.Reset,.Reset,reset.conditional_guard)
            }
            for frame>0 {
                frame-=1
                if s.chain[frame].kind==.Return && s.chain[frame].site.entry==created.entry { break }
            }
            if frame==0 { break }
            call:=s.chain[frame].call
            incoming:=cleanup_edges(idx.backward,arena)
            for arc in incoming.arcs { edge:=cleanup_bound(incoming,arc); if edge.call== -call { arena=edge.to; break } }
            created=idx.call_sites[call]
        }
    }
    if root.local!=0 {
        ends:=idx.scope_ends[idx.async_stack[root.local].scope]
        for end in ends {
            if !borrow_charge(s) { return }
            consider(s,&row,&retirement,&effect_guard,branch,end.guard,end,.Scope_End,.Scope_End,false)
            // This local belongs to the invocation that returned the address.
            // Its storage has ended by the time the caller receives the result.
            for edge in s.chain {
                if edge.kind!=.Return || edge.site.entry!=end.entry || !memory_runs_after(idx,edge.site,end) { continue }
                if cleanup_and(&idx.conditions,edge.site.guard,end.guard)==GUARD_FALSE { continue }
                row.state=.Scope_End; row.possible=branch!=GUARD_TRUE || s.uncertain_offset
                retirement={.Scope_End,end,edge.call}; effect_guard=end.guard
                break
            }
        }
    }
    moves:=idx.backing_moves[storage]
    for move in moves {
        if !borrow_charge(s) { return }
        if !memory_runs_after(idx,root.site,move) { continue }
        consider(s,&row,&retirement,&effect_guard,branch,move.guard,move,.Backing_Move,.May_Move,true)
    }
    slot_changes:=idx.map_slot_changes[storage]
    for change in slot_changes {
        if !borrow_charge(s) { return }
        if !memory_runs_after(idx,root.site,change.site) { continue }
        consider(s,&row,&retirement,&effect_guard,branch,change.site.guard,change.site,change.kind,.Map_Slot,true)
    }
    if s.truncated { return }
    steps:=make([dynamic]Memory_Evidence_Step,0,len(s.chain)+3,s.out)
    if row.owner.source.file!="" { append(&steps,Memory_Evidence_Step{.Local_Storage if root.local!=0 else .Static_Storage if storage in idx.static_storage else .Allocation,row.owner,0}) }
    // A derivation after a release (or after a move) is still based on the
    // stale address. Place that invalidation at its actual execution point.
    inserted:=false
    for i:=len(s.chain)-1;i>=0;i-=1 {
        edge:=s.chain[i]; site:=edge.site
        if !inserted && retirement.site.source.file!="" && (memory_runs_after(idx,retirement.site,site) || retirement.call!=0 && edge.kind==.Result && edge.call==retirement.call) { append(&steps,retirement); inserted=true }
        append(&steps,edge)
    }
    if !inserted && retirement.site.source.file!="" { append(&steps,retirement) }
    append(&steps,Memory_Evidence_Step{.Use,use,s.selected_call}); row.steps=steps[:]
    append(&s.overview.borrows,row)
    if retirement.site.source.file=="" { return }
    wi:=len(s.overview.borrows)
    w:=Memory_Warning{kind=.Use_After_Free,borrow_row=wi,allocation=row.allocation,allocator=row.allocator,owner= -1,
        ordered_call=row.call,earlier_release= -1,backing_access=true,backing_move=row.state==.May_Move,site=use,related=retirement.site,
        has_related=true,possible=row.possible,condition=cleanup_and(&idx.conditions,branch,cleanup_and(&idx.conditions,use.guard,effect_guard)),ordered_steps=row.steps}
    key:=borrow_warning_key(w)
    old,exists:=s.warnings[key]
    if !exists && row.call!=s.selected_call {
        // An intraprocedural check can have found the same access before its
        // result invocation was known. Upgrade that one witness only once.
        plain:=key; plain.call=s.selected_call
        if wi,ok:=s.warnings[plain]; ok && s.overview.warnings[wi].borrow_row==0 {
            old=wi; exists=true; delete_key(&s.warnings,plain)
        }
    }
    if exists {
        prior:=s.overview.warnings[old]
        if prior.borrow_row==0 || prior.allocation==w.allocation && prior.condition==w.condition {
            s.overview.warnings[old]=w; s.warnings[key]=old
            return
        }
    }
    s.warnings[key]=len(s.overview.warnings)
    append(&s.overview.warnings,w)
}

memory_borrow_lifetimes :: proc(idx:^Cleanup_Index,o:^Memory_Overview,out:mem.Allocator) {
    o.borrows.allocator=out
    if len(idx.borrow_uses)==0 { return }
    s:=Borrow_Search{idx=idx,overview=o,out=out}
    for a,i in idx.allocations { s.alloc[a.value]=i }
    for r,i in idx.releases {
        key:=idx.field_origin[r.value] if r.value in idx.field_origin else r.value
        list:=s.releases[key]; append(&list,i); s.releases[key]=list
    }
    for w,i in o.warnings { if w.kind==.Use_After_Free { s.warnings[borrow_warning_key(w)]=i } }
    for key in idx.borrow_args {
        callers:=s.callers[key[1]]; append(&callers,key[0]); s.callers[key[1]]=callers
    }
    for _,&calls in s.callers { slice.sort(calls[:]) }
    for ob in idx.borrow_uses {
        if cleanup_stopping(idx) { return }
        borrow:=ob.link; use:=Cleanup_Access{site=ob.site}
        clear(&s.calls); s.use=use; s.work=0; s.truncated=false; s.uncertain_offset=false; clear(&s.chain)
        borrow_path(&s,borrow,GUARD_TRUE)
    }
}
