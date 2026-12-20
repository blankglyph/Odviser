package engine

import "base:runtime"
import "core:mem"
import "core:slice"

// Only the field tab requests these examples. The hops borrow the same
// immutable generation as a parameter explanation. The query arena owns
// the slices, including the exact route chosen for each row.
STATE_FIELD_HOPS :: 32 // includes the store
STATE_FIELD_PER_INPUT :: 8
STATE_FIELD_EXAMPLES :: 2048
STATE_FIELD_VISITS :: 65536
State_Field_Example :: struct {
    index:^State_Index,
    hops:[]State_Parameter_Hop,
}
State_Field_Examples :: struct {
    status:State_Query_Status,
    examples:[]State_Field_Example,
    inputs:int,
    limited:bool,
}

state_field_explain :: proc(index:^State_Index,example:State_Field_Example) -> State_Parameter_Explanation {
    if status:=state_index_status(index); status!=.Ready { return {status=status} }
    if index!=example.index || len(example.hops)<2 { return {status=.Invalid} }
    result:=State_Parameter_Explanation{status=.Ready}
    // Copy into the new tab so the field tab can be closed independently.
    append(&result.hops,..example.hops)
    for h in example.hops { state_parameter_extend(index,&result,h.use) }
    return result
}

// Only a bare store through a pointer (set(&p.field)) can acquire its
// destination from an enclosing call. A trailing element, another field
// or a write through a pointer field cannot become a store to this slot.
State_Field_End :: enum { Other, Pending, Match }
state_field_end :: proc(path:[]State_Parameter_Step,target:State_Target) -> State_Field_End {
    if len(path)==0 || len(path)==1 && path[0].kind==.Dereference { return .Pending }
    last:=path[len(path)-1]
    if last.kind==.Field && last.field==target { return .Match }
    return .Other
}

state_field_before :: proc(a,b:[]State_Parameter_Hop) -> bool {
    x,y:=a[0].parameter.binding,b[0].parameter.binding
    if x.file!=y.file { return x.file<y.file }
    if x.offset!=y.offset { return x.offset<y.offset }
    if len(a)!=len(b) { return len(a)<len(b) }
    for h,i in a {
        left,right:=h.use.token.pos.offset,b[i].use.token.pos.offset
        if left!=right { return left<right }
    }
    return false
}

// A generic store like n^ = 1 only matters when a caller can supply
// this field's address. Mark potential recipients through bare forwarding
// so unrelated pointer chains cannot consume the field search limits.
state_field_arguments :: proc(index:^State_Index,target:State_Target,heads:[]int,edges:[]State_Call_Edge) -> []bool {
    bound:=make([]bool,len(index.parameters))
    work:[dynamic]int
    for &p,i in index.parameters {
        if p.indirect.use==0 { continue }
        for j:=len(p.uses)-1; j>=0; j-=1 {
            u:=&p.uses[j]
            if u.call==0 { continue }
            id:=index.calls[u.call-1].callee
            edges[u.call-1]={i,j,heads[id]}
            heads[id]=int(u.call)
            if !bound[id] && state_field_end(u.path,target)==.Match {
                bound[id]=true
                append(&work,id)
            }
        }
    }
    for i:=0; i<len(work); i+=1 {
        for &u in index.parameters[work[i]].uses {
            if u.call==0 || state_field_end(u.path,target)!=.Pending { continue }
            id:=index.calls[u.call-1].callee
            if bound[id] { continue }
            bound[id]=true
            append(&work,id)
        }
    }
    return bound
}

// Walk back from possible stores, shortest routes first. Keep the reverse
// graph and unbound pointer writes in scratch only. Cap both the work and
// the output, even when a small diamond has exponentially many paths.
state_field_examples :: proc(index:^State_Index,selection:State_Selection) -> State_Field_Examples {
    if status:=state_index_status(index); status!=.Ready { return {status=status} }
    target,status:=state_selection(index,selection)
    if status!=.Ready { return {status=status} }
    if target.field=="" { return {status=.Invalid} }
    result:=State_Field_Examples{status=.Ready}
    if len(index.calls)==0 { return result }

    out:=context.allocator
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    heads:=make([]int,len(index.parameters))
    edges:=make([]State_Call_Edge,len(index.calls))
    bound:=state_field_arguments(index,target,heads,edges)
    Chain :: struct { id:int, fact:State_Call_Fact, hops:[]State_Parameter_Hop }
    queue:[dynamic]Chain
    for &p,i in index.parameters {
        if heads[i]==0 || p.direct==0 { continue }
        for &u in p.uses {
            if u.reason!=.None || u.kind!=.Write && u.kind!=.Read_Write { continue }
            end:=state_field_end(u.path,target)
            if end==.Other || end==.Pending && !bound[i] { continue }
            if len(queue)>=STATE_FIELD_VISITS { result.limited=true; break }
            fact,_:=state_call_project(&u,.Slot)
            store:=make([]State_Parameter_Hop,1)
            store[0]={&p,&u,nil}
            append(&queue,Chain{i,fact,store})
        }
    }

    counts:=make([][State_Field_End]u8,len(index.parameters))
    rows:[dynamic]State_Field_Example
    path:State_Parameter_Explanation
    visits,level_end:=0,0
    search: for cursor:=0; cursor<len(queue); cursor+=1 {
        if cursor==level_end {
            // A capped sample must not depend on the order in which the
            // catalog visited the callees at this distance.
            level_end=len(queue)
            slice.sort_by(queue[cursor:],proc(a,b:Chain) -> bool {
                x,y:=a.hops[0].parameter.key.entry,b.hops[0].parameter.key.entry
                if x.name!=y.name { return x.name<y.name }
                return state_field_before(a.hops,b.hops)
            })
        }
        item:=queue[cursor]
        for id:=heads[item.id]; id!=0; {
            edge:=edges[id-1]
            id=edge.next
            visits+=1
            if visits>STATE_FIELD_VISITS { result.limited=true; break search }
            p:=&index.parameters[edge.caller]
            u:=&p.uses[edge.use]
            fact,ok:=state_call_project(u,item.fact)
            if !ok { continue }
            // Permit a recursive call to a direct store, but never unroll
            // the same forwarding edge twice in a single example.
            repeat:=false
            for h in item.hops { if h.use==u { repeat=true; break } }
            if repeat { continue }
            if len(item.hops)>=STATE_FIELD_HOPS { result.limited=true; continue }

            clear(&path.path)
            path.address=false; path.path_limited=false
            state_parameter_extend(index,&path,u)
            for h in item.hops { state_parameter_extend(index,&path,h.use) }
            if path.path_limited { result.limited=true; continue }
            end:=state_field_end(path.path[:],target)
            if end==.Other || end==.Pending && !bound[edge.caller] { continue }
            count:=&counts[edge.caller][end]
            if count^>=STATE_FIELD_PER_INPUT { result.limited=true; continue }
            if end==.Match && len(rows)>=STATE_FIELD_EXAMPLES { result.limited=true; break search }
            allocator:=out if end==.Match else context.allocator
            hops:=make([]State_Parameter_Hop,len(item.hops)+1,allocator)
            hops[0]={p,u,index.calls[u.call-1].expr}
            copy(hops[1:],item.hops)
            if end==.Match {
                if count^==0 { result.inputs+=1 }
                append(&rows,State_Field_Example{index,hops})
            }
            count^+=1
            if heads[edge.caller]!=0 { append(&queue,Chain{edge.caller,fact,hops}) }
        }
    }
    slice.sort_by(rows[:],proc(a,b:State_Field_Example) -> bool { return state_field_before(a.hops,b.hops) })
    result.examples=slice.clone(rows[:],out)
    return result
}
