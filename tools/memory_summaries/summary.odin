package main

import "core:mem"
import e "../../src/engine"

// Experiment only. One immutable index and one observation mask per session.
// No guard, allocator, order, backward, origin or witness queries enter here.
Session :: struct {
    idx:^e.Cleanup_Index,
    observed:[]bool,
    first:[]int,
    storage:mem.Allocator,
    rows:map[int]^Row,
    disabled:bool,
    stats:Stats,
}
Stats :: struct {
    builds,hits,states,arcs,applications,pending_links,fallbacks:int,
}
Answer :: struct { reached:e.Cleanup_Reached, limited:bool }
Link :: struct { from,ordinal,target:int } // layered source, original arc position, layered destination
Row :: struct {
    input:int,
    seen:map[int]bool,
    observations,shared:[dynamic]int,
    children:[dynamic]Link,
    exits:map[int][dynamic]Link,
    complete:bool,
}
Pending :: struct { row:^Row, fact:int }
Build :: struct {
    queue:[dynamic]Pending,
    waiting:map[[2]int][dynamic]^Row,
    created:[dynamic]^Row,
}

// These bounds can only reject the experiment. They never bound the oracle.
// At queue position 4096 the normal search can install open-state dominance.
// Decline before that optimization could affect scheduling or work accounting.
MAX_PROVEN_STATES :: 4096
MAX_CACHED_STATES :: 65536
MAX_CACHED_ARCS :: 500000

direct :: proc(s:^Session,seed,limit:int)->Answer {
    search:=e.Cleanup_Search{index=s.idx,first_state=s.first}
    hits:=e.cleanup_flow(&search,s.idx.forward,[]int{seed},{observations=s.observed},work_limit=limit)
    return {hits,search.limited}
}

enqueue :: proc(s:^Session,b:^Build,row:^Row,fact:int) {
    if fact in row.seen || s.disabled { return }
    if s.stats.states>=MAX_CACHED_STATES || len(row.seen)>=MAX_PROVEN_STATES {
        s.disabled=true
        return
    }
    {
        context.allocator=s.storage
        row.seen[fact]=true
    }
    s.stats.states+=1
    append(&b.queue,{row,fact})
}

intern :: proc(s:^Session,b:^Build,input:int)->^Row {
    if r,ok:=s.rows[input]; ok { return r }
    row:^Row
    {
        context.allocator=s.storage
        row=new(Row)
        row.input=input
        s.rows[input]=row
    }
    append(&b.created,row)
    enqueue(s,b,row,input)
    s.stats.builds+=1
    return row
}

// Least fixed point for all newly demanded entry facts. Register dependencies
// before visiting a child. Replay earlier exits, then wake parents on new ones.
// This also handles cycles with no finite return. Nothing partial is published.
resolve :: proc(s:^Session,input:int)->^Row {
    if r,ok:=s.rows[input]; ok {
        assert(r.complete)
        s.stats.hits+=1
        return r
    }
    b:Build
    root:=intern(s,&b,input)
    for head:=0;head<len(b.queue);head+=1 {
        if s.disabled || e.cleanup_stopping(s.idx) { s.disabled=true; return nil }
        row,fact:=b.queue[head].row,b.queue[head].fact
        v,layer:=e.cleanup_fact_value(fact),fact%e.CLEANUP_LAYERS
        if s.observed[v] {
            context.allocator=s.storage
            append(&row.observations,fact)
        }
        if s.idx.shared[v] {
            context.allocator=s.storage
            append(&row.shared,fact)
            continue
        }
        window:=e.cleanup_edges(s.idx.forward,v)
        for arc,i in window.arcs {
            if s.disabled || s.stats.arcs>=MAX_CACHED_ARCS || (i%1024==0 && e.cleanup_stopping(s.idx)) {
                s.disabled=true
                return nil
            }
            s.stats.arcs+=1
            edge:=e.cleanup_bound(window,arc)
            target:=e.cleanup_fact(edge.to,layer)
            if edge.call==0 {
                layers,n:=e.cleanup_layers_after(edge.kind,layer,false)
                for k in 0..<n { enqueue(s,&b,row,e.cleanup_fact(edge.to,layers[k])) }
            } else if edge.call>0 {
                if old,ok:=s.rows[target]; ok && !old.complete { s.stats.pending_links+=1 }
                child:=intern(s,&b,target)
                {
                    context.allocator=s.storage
                    append(&row.children,Link{fact,i,target})
                }
                if !child.complete {
                    _,waiting,_,_:=map_entry(&b.waiting,[2]int{target,edge.call})
                    append(waiting,row)
                }
                for exit in child.exits[edge.call] { enqueue(s,&b,row,exit.target) }
            } else {
                call:= -edge.call
                {
                    context.allocator=s.storage
                    _,list,_,_:=map_entry(&row.exits,call)
                    append(list,Link{fact,i,target})
                }
                for parent in b.waiting[{row.input,call}] { enqueue(s,&b,parent,target) }
            }
        }
    }
    if s.disabled { return nil }
    for r in b.created { r.complete=true }
    return root
}

Open :: struct {
    facts,entries:[dynamic]int,
    visited,applied:map[int]bool,
    result:e.Cleanup_Reached,
    count:int,
}
push :: proc(q:^Open,fact:int) {
    if fact in q.visited { return }
    q.visited[fact]=true
    append(&q.facts,fact)
    q.count+=1
}

// Closed observations are existential. Only a matching return or shared
// storage can introduce an open fact. Project each reachable entry once.
apply :: proc(s:^Session,q:^Open,root:^Row,bound:int)->bool {
    if root.input in q.applied { return true }
    clear(&q.entries)
    append(&q.entries,root.input)
    for head:=0;head<len(q.entries);head+=1 {
        if e.cleanup_stopping(s.idx) { return false }
        input:=q.entries[head]
        if input in q.applied { continue }
        q.applied[input]=true
        row:=s.rows[input]
        assert(row.complete)
        s.stats.applications+=1
        q.count+=len(row.seen)
        if q.count>bound { return false }
        for fact in row.observations {
            hits:=q.result[fact]; hits+={.Reached}; q.result[fact]=hits
        }
        for fact in row.shared { push(q,fact) }
        for link in row.children { append(&q.entries,link.target) }
    }
    return true
}

try_summary :: proc(s:^Session,seed,limit:int)->(Answer,bool) {
    bound:=min(limit,MAX_PROVEN_STATES,e.CLEANUP_FLOW_LIMIT)
    if s.disabled || bound<1 || seed%e.CLEANUP_LAYERS!=1 || e.cleanup_stopping(s.idx) { return {},false }
    q:Open
    push(&q,seed)
    for head:=0;head<len(q.facts);head+=1 {
        if q.count>bound || e.cleanup_stopping(s.idx) { return {},false }
        fact:=q.facts[head]
        v,layer:=e.cleanup_fact_value(fact),fact%e.CLEANUP_LAYERS
        if s.observed[v] { q.result[fact]={.Reached,.Unmatched} }
        window:=e.cleanup_edges(s.idx.forward,v)
        for arc,i in window.arcs {
            if q.count>bound || (i%1024==0 && e.cleanup_stopping(s.idx)) { return {},false }
            edge:=e.cleanup_bound(window,arc)
            target:=e.cleanup_fact(edge.to,layer)
            if edge.call>0 {
                child:=resolve(s,target)
                if child==nil || !apply(s,&q,child,bound) { return {},false }
                for exit in child.exits[edge.call] { push(&q,exit.target) }
            } else if edge.call<0 { push(&q,target) }
            else {
                layers,n:=e.cleanup_layers_after(edge.kind,layer,false)
                for k in 0..<n { push(&q,e.cleanup_fact(edge.to,layers[k])) }
            }
        }
    }
    if q.count>bound || e.cleanup_stopping(s.idx) { return {},false }
    return {q.result,false},true
}

query :: proc(s:^Session,seed:int,limit:=e.CLEANUP_FLOW_LIMIT)->Answer {
    if answer,ok:=try_summary(s,seed,limit); ok { return answer }
    s.stats.fallbacks+=1
    return direct(s,seed,limit)
}
