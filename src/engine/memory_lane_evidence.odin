package engine

import "core:fmt"
import ast "core:odin/ast"

// One row represents one overview outcome, even when several rows start at
// the same expression. Stack cells and unbound inputs have no instance.
Memory_Lane_Instance :: struct {
    allocation,allocator,call,track,result:int,
    selection:Memory_Evidence_Selection,
    fate:Memory_Fate, stop:Memory_Evidence_Stop,
    storage,group,caller:string,
    origin:Cleanup_Site,
    focused:bool,
    stop_reason:string,
    endpoint:Cleanup_Site,
}
Memory_Lane_Event :: struct {
    instance:^Memory_Lane_Instance, kind:Memory_Evidence_Kind, possible:bool,
}
Memory_Lane_Model :: struct {
    lookup:^Memory_Evidence_Index, entry:int,
    starts:map[Memory_Loop_Key][dynamic]^Memory_Lane_Instance,
    inputs:map[int][dynamic]^Memory_Lane_Instance,
    incoming:map[Memory_Loop_Key][dynamic]^Memory_Lane_Instance,
    elements:map[Memory_Loop_Key][dynamic]^Memory_Lane_Instance,
    events:map[Memory_Loop_Key][dynamic]Memory_Lane_Event,
    releases:map[Memory_Loop_Key][dynamic]int,
    hazards:map[Memory_Loop_Key][dynamic]Memory_Loop_Key,
    prior_hazards:map[Memory_Loop_Key]bool,
    guards:map[Memory_Loop_Key]bool,
    opaque:map[Memory_Loop_Key][dynamic]Source_Location,
    limited:bool,
}
memory_lane_event :: proc(m:^Memory_Lane_Model,loc:Memory_Loop_Key,event:Memory_Lane_Event) {
    list:=m.events[loc]
    for &old in list { if old.instance==event.instance && old.kind==event.kind {
        old.possible=old.possible && event.possible; return
    } }
    append(&list,event); m.events[loc]=list
}
memory_lane_witness :: proc(m:^Memory_Lane_Model,c:^Catalog,path:^Memory_Evidence,focused:bool,resets:[]Evidence_Reset_Site=nil,outcome:^Memory_Outcome=nil) -> ^Memory_Lane_Instance {
    idx,o:=m.lookup.index,m.lookup.overview
    ai:=path.allocation
    if ai<0 || ai>=len(idx.allocations) { return nil }
    a:=idx.allocations[ai]
    item:=new(Memory_Lane_Instance)
    item^={allocation=ai,allocator=path.allocator,call=path.call,selection=path.selection,fate=path.fate,stop=path.stop,origin=a.site,focused=focused}
    item.stop_reason=path.stop_reason
    if len(path.steps)>0 { item.endpoint=path.steps[len(path.steps)-1].site }
    if path.allocator>=0 {
        group:=o.allocators[path.allocator]; item.storage=memory_allocator_display(group)
        if group.kind==.Arena {
            item.group=item.storage
        } else if group.kind==.Temp {
            if group.has_site { item.group=fmt.aprintf("%s · %s:%d",group.label,c.entries[group.site.entry].name,group.site.source.line) }
            else { item.group=group.label }
        }
    }
    if path.call!=0 {
        call:=idx.call_sites[path.call]
        item.caller=fmt.aprintf("%s:%d",c.entries[call.entry].name,call.source.line)
    }
    start:=Memory_Loop_Key{}
    if a.site.entry==m.entry { start=memory_loop_site(idx,a.site) }
    projected,incoming:=Memory_Loop_Key{},Memory_Loop_Key{}; in_value:=false; param:= -1
    for step in path.steps {
        if step.kind==.Allocation { in_value=true }
        if !in_value { continue }
        key:=memory_loop_site(idx,step.site)
        here:=step.site.entry==m.entry
        if here {
            #partial switch step.kind {
            case .Argument: projected=key
            case .Result:
                projected={}
                if start.source.file=="" {
                    start=key
                    extra:=idx.additional_results[step.call]
                    if len(extra)>0 {
                        search:=Cleanup_Search{index=idx}
                        reached:=cleanup_flow(&search,idx.forward,[]int{cleanup_fact(a.value,1)},{})
                        item.result= -1
                        if cleanup_reached(reached,step.call) { item.result=0 }
                        else { for value,i in extra { if cleanup_reached(reached,value) { item.result=i+1; break } } }
                        m.limited=m.limited || search.limited
                    }
                }
            case .Element:
                list:=m.elements[key]; append(&list,item); m.elements[key]=list
            case .Ownership_Transfer,.Callback,.Thread:
                projected={}; memory_lane_event(m,key,{item,step.kind,true})
            case .Release,.Release_Attempt,.Reset,.Opaque_Call:
                memory_lane_event(m,key,{item,step.kind,path.possible})
                entries:=m.releases[key]; for ri in entries {
                    rel:=idx.releases[ri]
                    if pi,ok:=idx.release_params[rel.value]; ok && pi[0]==m.entry { param=pi[1] }
                    else if rel.through==0 { incoming=memory_loop_site(idx,rel.site) }
                }
            }
        } else {
            if step.kind==.Callback || step.kind==.Thread { projected={} }
            if projected.source.file!="" && (step.kind==.Release || step.kind==.Reset || step.kind==.Release_Attempt) {
                conditional:=path.possible || step.site.guard!=GUARD_TRUE
                memory_lane_event(m,projected,{item,step.kind,conditional})
            }
        }
    }
    if start.source.file=="" && outcome!=nil && outcome.call!=0 && outcome.result!="" {
        call:=idx.call_sites[outcome.call]
        if call.entry==m.entry {
            start=memory_loop_site(idx,call)
            extra:=idx.additional_results[outcome.call]
            for v,i in extra { if idx.call_result_names[v]==outcome.result { item.result=i+1; break } }
        }
    }
    if start.source.file!="" && item.result>=0 {
        list:=m.starts[start]; append(&list,item); m.starts[start]=list
    } else if param>=0 {
        list:=m.inputs[param]; append(&list,item); m.inputs[param]=list
    } else if incoming.source.file!="" {
        list:=m.incoming[incoming]; append(&list,item); m.incoming[incoming]=list
    }
    for reset in resets {
        if reset.site.entry==m.entry { memory_lane_event(m,memory_loop_site(idx,reset.site),{item,.Reset,reset.possible}) }
    }
    if !focused && path.stop==.Search_Limit { m.limited=true }
    return item
}
// Reverse reachability trims the candidate set. Only a matched overview
// witness can connect an external allocation to a local receiving call.
MEMORY_LANE_OUTCOME_LIMIT :: 512
// Background witnesses for a procedure's lanes keep a smaller budget than a
// selected path, so opening a procedure stays fast.
MEMORY_LANE_EVIDENCE_LIMIT :: 4096
memory_lane_model :: proc(lookup:^Memory_Evidence_Index,c:^Catalog,entry:int,focus:^Memory_Evidence) -> Memory_Lane_Model {
    m:=Memory_Lane_Model{lookup=lookup,entry=entry}
    idx:=lookup.index; seeds:[dynamic]int
    for w in lookup.overview.warnings {
        if w.site.entry==entry && w.kind==.Use_After_Free && w.has_related {
            if w.prior_iteration { m.prior_hazards[memory_loop_site(idx,w.site)]=true }
            earlier:=m.hazards[memory_loop_site(idx,w.site)]; append(&earlier,memory_loop_site(idx,w.related)); m.hazards[memory_loop_site(idx,w.site)]=earlier
        }
    }
    for r,i in idx.releases { if r.site.entry==entry {
        list:=m.releases[memory_loop_site(idx,r.site)]; append(&list,i); m.releases[memory_loop_site(idx,r.site)]=list
        memory_value_seeds(&seeds,r.value)
    } }
    for r in idx.resets { if r.site.entry==entry {
        if r.implicit_guard { m.guards[memory_loop_site(idx,r.site)]=true }
    } }
    for ri,call in idx.opaque_sites { if call.entry==entry && idx.reads[ri].unknown {
        list:=m.opaque[memory_loop_site(idx,call)]; append(&list,idx.reads[ri].site.source); m.opaque[memory_loop_site(idx,call)]=list
    } }
    for r in idx.reads { if r.site.entry==entry { memory_value_seeds(&seeds,r.value) } }
    for call,site in idx.call_sites { if site.entry==entry {
        memory_value_seeds(&seeds,call)
        entries:=idx.additional_results[call]; for v in entries { memory_value_seeds(&seeds,v) }
    } }
    search:=Cleanup_Search{index=idx}
    reached:=cleanup_flow(&search,idx.backward,seeds[:],{backward=true})
    m.limited=m.limited || search.limited
    focused:^Memory_Lane_Instance
    if focus!=nil { focused=memory_lane_witness(&m,c,focus,true) }
    remaining:=MEMORY_LANE_OUTCOME_LIMIT
    resets:=make([dynamic]Evidence_Reset_Site)
    matched_focus:=false
    // Keep the current procedure's own allocations and named results visible
    // even if a high fan-in field exhausts the witness budget.
    for pass in 0..<3 {
        for a,ai in idx.allocations {
            for &x,oi in lookup.overview.allocations[ai].outcomes {
                local:=a.site.entry==entry
                receiver:=x.call!=0 && idx.call_sites[x.call].entry==entry
                priority:=0 if local else 1 if receiver else 2
                if pass!=priority || pass==2 && !cleanup_reached_at(reached,a.value,1) { continue }
                selection:=Memory_Evidence_Selection{.Outcome,ai,oi}
                path:=Memory_Evidence{selection=selection,allocation=ai,call=x.call,allocator=x.allocator,fate=x.fate,stop=.Search_Limit,
                    stop_reason="Drawer outcome limit reached. Open this outcome in Lifecycle to trace it separately."}
                clear(&resets)
                if remaining>0 {
                    remaining-=1
                    path=memory_evidence(lookup,selection,MEMORY_LANE_EVIDENCE_LIMIT,reset_sites=&resets)
                } else {
                    m.limited=true
                    if pass==2 { return m }
                }
                match:=!matched_focus && focused!=nil && focused.allocation==ai && focused.call==x.call &&
                       focused.allocator==x.allocator && focused.fate==x.fate
                if match && focus.selection.kind==.Outcome { match=focus.selection==selection }
                if !match { memory_lane_witness(&m,c,&path,false,resets[:],&x); continue }
                matched_focus=true
                for reset in resets {
                    if reset.site.entry==entry { memory_lane_event(&m,memory_loop_site(idx,reset.site),{focused,.Reset,reset.possible}) }
                }
            }
        }
    }
    return m
}
memory_lane_tracks :: proc(r:^Memory_Reader,items:[]^Memory_Lane_Instance,hint:string,at,result:int) -> int {
    ids:[dynamic]int
    for item in items {
        if item.result!=result { continue }
        if item.track==0 {
            name:=hint if hint!="" else item.origin.label
            id:=memory_track(r,name,item.origin.text,item.group,at)
            r.trace.tracks[id].instance=item; item.track=id
        }
        append(&ids,item.track)
    }
    if len(ids)==0 { return 0 }
    for id in ids { r.trace.tracks[id].family=ids[:] }
    return ids[0]
}
memory_lane_inputs :: proc(r:^Memory_Reader,param:int,name:string) -> int {
    items:=r.lanes.inputs[param]
    track:=memory_lane_tracks(r,items[:],name,0,0)
    for item in items { r.trace.tracks[item.track].incoming=true }
    return track
}
memory_lane_apply :: proc(r:^Memory_Reader,step:^Memory_Step,id:int,effect:Memory_Release_Effect,reset:=false) {
    if id<=0 { return }
    t:=&r.trace.tracks[id]; at:=len(r.trace.steps)-1
    if reset && t.last>=0 && t.last<at { return }
    step.effects+={effect}
    memory_append_unique(&step.uses,id)
    if step.track==0 || t.instance!=nil && t.instance.focused { step.track=id }
    switch effect {
    case .Effective:
        if t.last<0 { t.last=at }
        step.label="Release"
        if reset { step.label="Arena reset"; step.reset_arena=t.arena }
    case .Possible:
        memory_unknown(r,id); step.label="Possible reset" if reset else "Possible release"
    case .Mismatch,.Rejected: step.label="Ineffective release"
    }
    if card(step.effects)>1 { step.label="Mixed reset effects" if reset else "Mixed release effects" }
}
memory_lane_events :: proc(r:^Memory_Reader,step:^Memory_Step,unwind:=false) {
    m:=&r.lanes
    events:=m.events[{step.source,step.iteration}]
    for event in events {
        item:=event.instance; id:=item.track
        if id==0 { continue }
        #partial switch event.kind {
        case .Release,.Release_Attempt:
            // Indexed operand positions are applied to the actual binding on
            // the selected arm. Field effects can exist only in a witness.
            if len(m.releases[{step.source,step.iteration}])==0 {
                memory_lane_apply(r,step,id,.Possible if event.possible || event.kind==.Release_Attempt else .Effective)
            }
        case .Reset:
            if m.guards[{step.source,step.iteration}]==unwind { memory_lane_apply(r,step,id,.Possible if event.possible else .Effective,true) }
        case .Callback,.Thread:
            step.label="Callback transfer" if event.kind==.Callback else "Thread transfer"
            memory_append_unique(&step.uses,id); step.track=id; memory_unknown(r,id)
        case .Ownership_Transfer:
            step.label="Cleanup transferred to external code"; step.track=id; memory_append_unique(&step.uses,id)
        case .Opaque_Call: step.unknown=true; memory_unknown(r,id)
        }
    }
}
memory_lane_start :: proc(r:^Memory_Reader,step:^Memory_Step,items:[]^Memory_Lane_Instance,hint:string) -> Memory_Value {
    value:=Memory_Value{}; at:=len(r.trace.steps)-1
    count:=1
    for item in items { count=max(count,item.result+1) }
    value.results=make([]int,count)
    for i in 0..<count { value.results[i]=memory_lane_tracks(r,items[:],hint,at,i) }
    value.track=value.results[0]; step.results=value.results
    step.track=items[0].track
    step.label="Allocate" if items[0].origin.source==step.source else "Call result"
    return value
}
memory_lane_call :: proc(r:^Memory_Reader,step:^Memory_Step,x:^ast.Call_Expr,values:[]Memory_Value,hint:string) -> Memory_Value {
    m:=&r.lanes; idx:=m.lookup.index; o:=m.lookup.overview
    value:=Memory_Value{}
    if items:=m.starts[{step.source,step.iteration}]; len(items)>0 {
        growing:=idx.allocations[items[0].allocation].grows_existing
        value=memory_lane_start(r,step,items[:],items[0].origin.label if growing else hint)
        if growing {
            memory_bind(r,memory_slot(r,items[0].origin.label),value,len(r.trace.steps)-1)
            value={}; step.results=nil
        }
    }
    memory_lane_events(r,step)
    if m.guards[{step.source,step.iteration}] {
        step.label="Schedule guard"; append(&r.deferred,Memory_Lane_Defer{guard=x})
    }
    releases:=m.releases[{step.source,step.iteration}]
    for ri in releases {
        rel:=idx.releases[ri]
        for arg,i in x.args {
            actual:=memory_argument(arg)
            if i!=rel.argument { continue }
            id:=values[i].track
            if rel.descriptor_argument {
                backing:=0
                for slot in r.slots {
                    if slot.active && slot.cell!=0 && slot.cell==id { backing=slot.value.track; break }
                }
                id=backing
                if id==0 { continue }
            }
            if id==0 && !values[i].zero {
                slot:=memory_slot(r,memory_key(r,actual))
                if slot<=0 { continue }
                incoming:=m.incoming[{step.source,step.iteration}]
                id=memory_lane_tracks(r,incoming[:],r.slots[slot].name,r.slots[slot].value_since,0)
                if id==0 { id=memory_track(r,r.slots[slot].name,"Incoming storage","",r.slots[slot].value_since) }
                r.trace.tracks[id].incoming=true; memory_bind(r,slot,{track=id},r.slots[slot].value_since)
            }
            if id<=0 { continue }
            family:=r.trace.tracks[id].family
            if len(family)==0 { family=[]int{id} }
            for member in family {
                item:=r.trace.tracks[member].instance
                effect:=o.release_effects[ri]
                if item!=nil && item.allocator>=0 {
                    specific,ok:=o.allocators[item.allocator].effects[ri]
                    if !ok { effect=.Possible } else { effect=specific }
                }
                if effect==.Effective && rel.through!=0 && rel.guard!=rel.site.guard { effect=.Possible }
                memory_lane_apply(r,step,member,effect)
            }
        }
    }
    opaque_arguments:=m.opaque[{step.source,step.iteration}]
    for source in opaque_arguments {
        for arg,i in x.args { if location(memory_argument(arg))==source {
            step.unknown=true; memory_call_effect_unknown(r,values[i])
        } }
    }
    return value
}
