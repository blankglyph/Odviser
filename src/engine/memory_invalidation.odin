package engine

import "core:slice"
import ast "core:odin/ast"

Invalidation_Binding :: struct { evidence,access:int, input:Borrow_Input, guard:Cleanup_Predicate }
Invalidation_Access :: struct { binding:int, site:Cleanup_Site }
Invalidation_Clone :: struct { input:Borrow_Input, value:int, site:Cleanup_Site }

// Capture live bindings before the operation changes storage. Evidence IDs
// keep different assignments (including shadows and overwrites) distinct.
invalidation_snapshot :: proc(r:^Cleanup_Reader,site:Cleanup_Site) {
    refs:=[dynamic]Invalidation_Binding{}
    for slot,b in r.values {
        v:=b.value
        if v.backing_borrow==0 && v.id not_in r.b.allocated_values { continue }
        if b.site.source.file=="" { continue }
        if b.owner!=0 && b.owner not_in r.values { continue }
        if shadow:=r.names[b.site.label]; shadow!=0 && shadow!=slot { continue }
        input:=Borrow_Input{borrow_storage(r,v),v.backing_borrow}
        if v.binding!=0 {
            append(&refs,Invalidation_Binding{v.binding,v.binding,input,GUARD_TRUE})
        } else if v.backing_borrow!=0 {
            // After a control-flow join, accesses name the joined value;
            // each incoming assignment still has its own source and guard.
            edges:=cleanup_edges(r.b.index.backward,v.id)
            for arc in edges.arcs {
                edge:=cleanup_bound(edges,arc)
                if edge.evidence<=0 { continue }
                step:=r.b.index.evidence[edge.evidence-1]
                if step.kind==.Condition && step.site.binding>0 {
                    append(&refs,Invalidation_Binding{step.site.binding,-v.id,input,step.site.guard})
                }
            }
        }
    }
    // Live bindings come from a seeded map. Establish the same evidence
    // order before either walking on or checkpointing a procedure.
    if len(refs)>1 {
        slice.sort_by(refs[:],proc(a,b:Invalidation_Binding)->bool {
            if a.evidence!=b.evidence { return a.evidence<b.evidence }
            if a.access!=b.access { return a.access<b.access }
            if a.input.storage!=b.input.storage { return a.input.storage<b.input.storage }
            if a.input.link!=b.input.link { return a.input.link<b.input.link }
            return a.guard<b.guard
        })
    }
    if len(refs)>0 { r.b.index.invalidation_snapshots[{site.entry,site.order}]=refs[:] }
}

invalidation_record_clone :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,api:string,args:[]Cleanup_Value,value:int,site:Cleanup_Site) {
    formal:string
    switch api {
    case "core:strings.clone","core:strings.clone_to_cstring","core:strings.clone_from_bytes","core:strings.clone_from_cstring": formal="s"
    case "core:strings.clone_from_ptr": formal="ptr"
    case "core:slice.clone": formal="a"
    case: return
    }
    at:=cleanup_argument_index(n.args,formal,0); if at<0 { return }
    src:=args[at]
    append(&r.b.index.independent_clones,Invalidation_Clone{{borrow_storage(r,src),src.backing_borrow},value,site})
}

Invalidation_Kind :: enum { Free, Reset, Scope, Move }
invalidation_title :: proc(kind:Invalidation_Kind)->string {
    switch kind {
    case .Free: return "Individual release"
    case .Reset: return "Allocator reset"
    case .Scope: return "Scope exit"
    case .Move: return "Potentially moving resize"
    }
    return ""
}
borrow_invalidator :: proc(b:Memory_Borrow)->(step:Memory_Evidence_Step,found:bool) {
    for s in b.steps {
        #partial switch b.state {
        case .Released: if s.kind==.Release { return s,true }
        case .Reset: if s.kind==.Reset { return s,true }
        case .Scope_End: if s.kind==.Scope_End { return s,true }
        case .May_Move: if s.kind==.Backing_Move { return s,true }
        case .Map_Slot: if s.kind==.Container_Remove || s.kind==.Container_Store { return s,true }
        }
    }
    return
}
Invalidation_Key :: struct { kind:Invalidation_Kind, entry,order:int, source:Source_Location }
Invalidation_Event :: struct {
    kind:Invalidation_Kind, site:Cleanup_Site, reset:int, targets:[dynamic]int,
    effective,possible:bool, borrows:[dynamic]int,
}
Invalidation_Index :: struct {
    events:[dynamic]Invalidation_Event, by_source:map[Source_Location][dynamic]int,
    allocation:map[int]int, accesses:map[int][dynamic]int,
}
invalidation_index :: proc(idx:^Cleanup_Index,o:^Memory_Overview)->(out:Invalidation_Index) {
    ids:=make(map[Invalidation_Key]int,context.temp_allocator)
    add :: proc(out:^Invalidation_Index,ids:^map[Invalidation_Key]int,kind:Invalidation_Kind,site:Cleanup_Site,target:int,possible:=false,effective:=true,reset:= -1)->int {
        key:=Invalidation_Key{kind,site.entry,site.order,site.source}
        i,found:=ids^[key]
        if !found {
            i=len(out.events); ids^[key]=i
            append(&out.events,Invalidation_Event{kind=kind,site=site,reset=reset})
            rows:=out.by_source[site.source]; append(&rows,i); out.by_source[site.source]=rows
        }
        event:=&out.events[i]; event.effective=event.effective || effective
        event.possible=event.possible || possible
        if target!=0 && effective && !slice.contains(event.targets[:],target) { append(&event.targets,target) }
        return i
    }
    for a,i in idx.allocations { out.allocation[a.value]=i }
    for a,i in idx.reference_accesses {
        rows:=out.accesses[a.binding]; append(&rows,i); out.accesses[a.binding]=rows
    }
    for r,i in idx.releases {
        effect:=o.release_effects[i]
        add(&out,&ids,.Free,r.site,r.value,effect==.Possible || r.guard!=GUARD_TRUE,effect==.Effective || effect==.Possible)
    }
    for r,i in idx.resets { add(&out,&ids,.Reset,r.site,0,r.conditional_guard || r.site.guard!=GUARD_TRUE,reset=i) }
    for storage,sites in idx.backing_moves { for site in sites { add(&out,&ids,.Move,site,storage,true) } }
    for local,decl in idx.async_stack {
        ends:=idx.scope_ends[decl.scope]
        for end in ends { add(&out,&ids,.Scope,end,local,end.guard!=GUARD_TRUE) }
    }
    for b,i in o.borrows {
        step,yes:=borrow_invalidator(b); if !yes { continue }
        kind:Invalidation_Kind
        #partial switch step.kind {
        case .Release: kind=.Free
        case .Reset: kind=.Reset
        case .Scope_End: kind=.Scope
        case .Backing_Move: kind=.Move
        case: continue
        }
        // Uncertainty about one alias does not change the effect on the
        // allocation itself. A projected operation may only have a witness.
        at,known:=ids[{kind,step.site.entry,step.site.order,step.site.source}]
        if !known { at=add(&out,&ids,kind,step.site,0,b.possible) }
        append(&out.events[at].borrows,i)
    }
    return
}

Invalidation_Reference :: struct {
    site:Cleanup_Site, binding,call:int, possible:bool, uses:[dynamic]Cleanup_Site,
}
Invalidation_Backing :: struct {
    storage:int, site:Cleanup_Site, possible:bool, refs:[dynamic]Invalidation_Reference, clones:[dynamic]Invalidation_Copy,
}
Invalidation_Copy :: struct { site:Cleanup_Site, use:Cleanup_Site, shares_event:bool, released:Cleanup_Site }
Invalidation_Result :: struct { backings:[dynamic]Invalidation_Backing, limited:bool }

// Follow only the storage value. Elements inside a container have a
// different lifetime and must not appear just because the container is freed.
invalidation_origins :: proc(idx:^Cleanup_Index,inventory:^Invalidation_Index,value:int,limited:^bool)->(ids:[dynamic]int) {
    context.allocator=context.temp_allocator
    value:=value
    if from,ok:=idx.field_origin[value]; ok { value=from }
    if value in inventory.allocation || value in idx.async_stack { append(&ids,value); return }
    search:=Cleanup_Search{index=idx}
    reach:=cleanup_flow(&search,idx.backward,[]int{cleanup_fact(value,1)},{backward=true})
    limited^=limited^ || search.limited
    for fact,state in reach {
        if .Reached not_in state || fact%CLEANUP_LAYERS!=1 { continue }
        id:=cleanup_fact_value(fact)
        if id in inventory.allocation { append(&ids,id) }
    }
    return
}

// A joined borrow can retain more than one backing. Keep the path guard on
// each root, so the reset/free and the assignment must be feasible together.
invalidation_roots :: proc(idx:^Cleanup_Index,input:Borrow_Input,guard:Cleanup_Predicate,roots:^map[int]Cleanup_Predicate,work:^int,limited:^bool) {
    if guard==GUARD_FALSE { return }
    if work^>=BORROW_WORK_LIMIT { limited^=true; return }; work^+=1
    if input.link>0 {
        link:=idx.backing_borrows[input.link-1]
        if link.alternatives[0]!=0 {
            for child,i in link.alternatives { invalidation_roots(idx,{0,child},cleanup_and(&idx.conditions,guard,link.guards[i]),roots,work,limited) }
            return
        }
        if link.parent!=0 { invalidation_roots(idx,{0,link.parent},guard,roots,work,limited); return }
        if link.unknown { return }
        storage:=link.local if link.local!=0 else link.storage
        invalidation_roots(idx,{storage,0},guard,roots,work,limited); return
    }
    storage:=input.storage
    if from,ok:=idx.field_origin[storage]; ok { storage=from }
    if storage!=0 {
        if prior,ok:=roots^[storage]; ok { roots^[storage]=cleanup_or(&idx.conditions,prior,guard) }
        else { roots^[storage]=guard }
    }
}

invalidation_first_use :: proc(idx:^Cleanup_Index,ref:^Invalidation_Reference,site:Cleanup_Site) {
    // Keep separate first uses in mutually exclusive arms or callers. Order
    // numbers from different procedures do not form an execution timeline.
    covered:=GUARD_FALSE
    for earlier in ref.uses {
        if earlier.entry==site.entry && earlier.order==site.order && earlier.source==site.source { return }
        if memory_runs_after(idx,earlier,site) { covered=cleanup_or(&idx.conditions,covered,earlier.guard) }
    }
    if cleanup_and(&idx.conditions,site.guard,-covered)==GUARD_FALSE { return }
    for i:=len(ref.uses)-1;i>=0;i-=1 {
        later:=ref.uses[i]
        if !memory_runs_after(idx,site,later) { continue }
        reached:=site.guard
        for other in ref.uses {
            if memory_runs_after(idx,other,later) { reached=cleanup_or(&idx.conditions,reached,other.guard) }
        }
        if cleanup_and(&idx.conditions,later.guard,-reached)==GUARD_FALSE { ordered_remove(&ref.uses,i) }
    }
    append(&ref.uses,site)
}
invalidation_ref :: proc(b:^Invalidation_Backing,site:Cleanup_Site,binding,call:int,possible:bool)->^Invalidation_Reference {
    for &r in b.refs {
        if r.site.entry==site.entry && r.site.order==site.order && r.site.source==site.source && r.call==call {
            r.possible=r.possible || possible; return &r
        }
    }
    append(&b.refs,Invalidation_Reference{site=site,binding=binding,call=call,possible=possible})
    return &b.refs[len(b.refs)-1]
}

memory_invalidation :: proc(idx:^Cleanup_Index,o:^Memory_Overview,inventory:^Invalidation_Index,ei:int)->(result:Invalidation_Result) {
    if ei<0 || ei>=len(inventory.events) { return }
    result.limited=o.limited || memory_index_incomplete(idx)
    defer { result.limited=result.limited || memory_index_incomplete(idx) }
    event:=&inventory.events[ei]; if !event.effective { return }
    position:=make(map[int]int,context.temp_allocator)
    backing :: proc(idx:^Cleanup_Index,inventory:^Invalidation_Index,result:^Invalidation_Result,position:^map[int]int,storage:int,site:=Cleanup_Site{})->int {
        storage:=storage
        if from,ok:=idx.field_origin[storage]; ok { storage=from }
        if at,ok:=position^[storage]; ok { return at }
        at:=len(result.backings); position^[storage]=at; origin:=site
        if alloc,ok:=inventory.allocation[storage]; ok { origin=idx.allocations[alloc].site }
        else if local,ok:=idx.async_stack[storage]; ok { origin=local.declaration }
        append(&result.backings,Invalidation_Backing{storage=storage,site=origin}); return at
    }
    for target in event.targets {
        origins:=invalidation_origins(idx,inventory,target,&result.limited)
        if len(origins)==0 { backing(idx,inventory,&result,&position,target) }
        for id in origins {
            at:=backing(idx,inventory,&result,&position,id)
            result.backings[at].possible=len(origins)>1 || idx.uncertain_receiver[target]
        }
    }
    if event.reset>=0 {
        findings:=cleanup_findings(idx,event.reset)
        result.limited=result.limited || findings.limited
        for f in findings.items {
            if f.allocation<0 { continue }
            a:=idx.allocations[f.allocation]; at:=backing(idx,inventory,&result,&position,a.value)
            result.backings[at].possible=result.backings[at].possible || f.kind==.Prior_Allocation || f.site.entry!=event.site.entry || f.site.guard!=GUARD_TRUE
        }
        // Other procedures can retain a field across a reset. Attach such
        // stores only to allocations that reach the actual stored value.
        fields:=make(map[Source_Location]bool,context.temp_allocator)
        for f in findings.items {
            if f.kind==.External_Store || f.kind==.Prior_Store { fields[f.site.source]=true }
        }
        if len(fields)>0 {
            for store in idx.stores {
                if !fields[store.site.source] { continue }
                origins:=invalidation_origins(idx,inventory,store.value,&result.limited)
                for id in origins {
                    if at,ok:=position[id]; ok { invalidation_ref(&result.backings[at],store.site,0,0,true) }
                }
            }
        }
    }
    for bi in event.borrows {
        b:=o.borrows[bi]; storage:=0
        if b.allocation>=0 { storage=idx.allocations[b.allocation].value }
        else { for key in event.targets {
            if local,ok:=idx.async_stack[key]; ok && local.declaration.source==b.owner.source { storage=key; break }
        } }
        if storage==0 && len(event.targets)==1 { storage=event.targets[0] }
        at:=backing(idx,inventory,&result,&position,storage,b.owner)
        site:=b.use
        if b.use.binding>0 { site=idx.evidence[b.use.binding-1].site }
        else { for step in b.steps { if step.kind==.Backing_Borrow { site=step.site } } }
        ref:=invalidation_ref(&result.backings[at],site,b.use.binding,b.call,b.possible)
        invalidation_first_use(idx,ref,b.use)
    }
    roots:=make(map[int]Cleanup_Predicate,context.temp_allocator)
    invalidation_frame(idx,o,inventory,event,event.site,&position,&roots,&result)
    if event.reset>=0 { for caller in idx.resets[event.reset].callers {
        frame:=idx.call_sites[caller.call]; frame.guard=caller.guard
        local:=make(map[int]int,context.temp_allocator)
        for storage,at in position {
            if ai,ok:=inventory.allocation[storage]; ok && allocator_storage(idx,idx.allocations[ai].arena)==caller.arena {
                local[storage]=at
            }
        }
        invalidation_frame(idx,o,inventory,event,frame,&local,&roots,&result)
    } }
    for &b in result.backings {
        slice.sort_by(b.refs[:],proc(x,y:Invalidation_Reference)->bool {
            if x.site.source.file!=y.site.source.file { return x.site.source.file<y.site.source.file }
            if x.site.source.offset!=y.site.source.offset { return x.site.source.offset<y.site.source.offset }
            return x.call<y.call
        })
    }
    slice.sort_by(result.backings[:],proc(x,y:Invalidation_Backing)->bool {
        if x.site.source.file!=y.site.source.file { return x.site.source.file<y.site.source.file }
        if x.site.source.offset!=y.site.source.offset { return x.site.source.offset<y.site.source.offset }
        return x.storage<y.storage
    })
    return
}

invalidation_frame :: proc(idx:^Cleanup_Index,o:^Memory_Overview,inventory:^Invalidation_Index,event:^Invalidation_Event,
                           frame:Cleanup_Site,position:^map[int]int,roots:^map[int]Cleanup_Predicate,result:^Invalidation_Result) {
    captured:=idx.invalidation_snapshots[{frame.entry,frame.order}]
    for r in captured {
        site:=idx.evidence[r.evidence-1].site
        guard:=cleanup_and(&idx.conditions,r.guard,cleanup_and(&idx.conditions,site.guard,frame.guard))
        clear(roots); work:=0
        invalidation_roots(idx,r.input,guard,roots,&work,&result.limited)
        for storage,active in roots^ {
            at,match:=position^[storage]; if !match { continue }
            b:=&result.backings[at]
            conditional:=cleanup_and(&idx.conditions,frame.guard,-active)!=GUARD_FALSE
            ref:=invalidation_ref(b,site,r.evidence,0,event.possible || b.possible || conditional)
            accesses:=inventory.accesses[r.access]
            for ai in accesses {
                use:=idx.reference_accesses[ai].site
                if memory_runs_after(idx,frame,use) && cleanup_and(&idx.conditions,active,use.guard)!=GUARD_FALSE { invalidation_first_use(idx,ref,use) }
            }
        }
    }
    for clone in idx.independent_clones {
        if !memory_runs_after(idx,clone.site,frame) { continue }
        guard:=cleanup_and(&idx.conditions,clone.site.guard,frame.guard)
        clear(roots); work:=0
        invalidation_roots(idx,clone.input,guard,roots,&work,&result.limited)
        for storage,active in roots^ {
            at,match:=position^[storage]; if !match { continue }
            copy:=Invalidation_Copy{site=clone.site,shares_event=clone.value in position^}
            for r in captured {
                if r.input.storage!=clone.value { continue }
                accesses:=inventory.accesses[r.access]
                for ai in accesses {
                    use:=idx.reference_accesses[ai].site
                    if memory_runs_after(idx,frame,use) && cleanup_and(&idx.conditions,active,use.guard)!=GUARD_FALSE &&
                       (copy.use.source.file=="" || use.order<copy.use.order) { copy.use=use }
                }
            }
            for release,i in idx.releases {
                if release.value==clone.value && o.release_effects[i]==.Effective && memory_runs_after(idx,clone.site,release.site) &&
                   cleanup_and(&idx.conditions,guard,-release.guard)==GUARD_FALSE {
                    if copy.released.source.file=="" || release.site.order<copy.released.order { copy.released=release.site }
                }
            }
            append(&result.backings[at].clones,copy)
        }
    }
}

