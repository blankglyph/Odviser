package engine

import "base:runtime"
import "core:mem"

// When the union of all matched store searches is too large to summarize,
// share only the immutable transitions. A row is one exact (value, role).
// Edges retain insertion order, multiplicity and signed call identity. The
// per-store queue still counts the original (invocation, fact) states.
Cleanup_Store_Node :: struct {
    fact:int,
    frame:i32,  // compact visited-set directory for callable entries only
    first,allocation:i32, // allocation index + 1, or zero for a non-origin
    shared,covered:bool,
}
Cleanup_Store_Arc :: struct { to,call:i32 }
Cleanup_Store_Plan :: struct {
    nodes:[dynamic]Cleanup_Store_Node, edges:[dynamic]Cleanup_Store_Arc,
    seeds:map[int]i32,
    calls:map[[2]i32]i32, // (callee entry row, call site) -> positive route ID
    sites:[dynamic]i32,
    routes:[]Store_Frame_Routes,
    frames:int,
    ready:bool,
}

// A closed frame can only return to one of its own call sites. A single
// route is exact. For multiple routes the mask only rejects absent sites,
// and every possible match still goes through the complete pair index.
Store_Frame_Routes :: struct { single:i32, sites:u64 }

cleanup_destroy_store_plan :: proc(p:^Cleanup_Store_Plan) {
    delete(p.routes,runtime.heap_allocator())
    delete(p.nodes); delete(p.edges); delete(p.seeds); delete(p.calls); delete(p.sites)
    p^={}
}

// These are storage ceilings on an optional index, never search budgets.
// If the plain backward slice is too wide, use the original matched walk.
cleanup_compile_stores :: proc(idx:^Cleanup_Index,seeds:[]int,roles:[]u8,facts:map[int]int,covered:[]u16=nil)->(p:Cleanup_Store_Plan) {
    context.allocator=runtime.heap_allocator()
    ids:=make(map[int]i32)
    defer delete(ids)
    p.seeds=make(map[int]i32)
    // The caller owns partial buffers too. Named results can be copied
    // before deferred statements run, so never free a returned plan here.
    // Row zero denotes the open invocation, never a fact.
    append(&p.nodes,{})
    append(&p.sites,0)
    intern :: proc(p:^Cleanup_Store_Plan,ids:^map[int]i32,roles:[]u8,fact:int)->i32 {
        if fact<CLEANUP_LAYERS || roles[cleanup_fact_value(fact)] & (1<<uint(fact%CLEANUP_LAYERS))==0 { return 0 }
        if id,ok:=ids^[fact]; ok { return id }
        id:=i32(len(p.nodes))
        ids^[fact]=id
        append(&p.nodes,{fact=fact})
        return id
    }
    for seed in seeds { p.seeds[seed]=intern(&p,&ids,roles,seed) }
    for i:=1;i<len(p.nodes);i+=1 {
        if i%1024==0 && cleanup_stopping(idx) { return }
        fact:=p.nodes[i].fact
        value,layer:=cleanup_fact_value(fact),fact%CLEANUP_LAYERS
        p.nodes[i].first=i32(len(p.edges))
        p.nodes[i].shared=idx.shared[value]
        p.nodes[i].covered=covered!=nil && covered[value] & (1<<uint(layer))!=0
        if a,ok:=facts[fact]; ok {
            if a<0 || a>=int(max(i32)) { return }
            p.nodes[i].allocation=i32(a+1)
        }
        window:=cleanup_edges(idx.backward,value)
        for arc in window.arcs {
            edge:=cleanup_bound(window,arc)
            if edge.call < -int(max(i32)) || edge.call>int(max(i32)) { return }
            layers,count:=[3]int{layer,0,0},1
            if edge.call==0 { layers,count=cleanup_layers_after(edge.kind,layer,true) }
            for j in 0..<count {
                target:=intern(&p,&ids,roles,cleanup_fact(edge.to,layers[j]))
                if target==0 { continue }
                route:=i32(edge.call)
                if route>0 {
                    if p.nodes[target].frame==0 {
                        p.frames+=1
                        p.nodes[target].frame=i32(p.frames)
                    }
                    key:=[2]i32{target,route}
                    if id,known:=p.calls[key]; known { route=id }
                    else {
                        append(&p.sites,route)
                        route=i32(len(p.sites)-1)
                        p.calls[key]=route
                    }
                }
                append(&p.edges,{target,route})
            }
            if len(p.nodes)>8_000_000 || len(p.edges)>32_000_000 || len(p.sites)>1_000_000 {
                bench_add(.store_plan_declined,1)
                return
            }
        }
    }
    p.routes=make([]Store_Frame_Routes,p.frames+1)
    for key,id in p.calls {
        route:=&p.routes[p.nodes[key[0]].frame]
        route.single=id if route.single==0 else -1
        route.sites|=u64(1)<<uint(key[1]&63)
    }
    append(&p.nodes,{first=i32(len(p.edges))})
    bench_add(.store_plan_rows,len(p.nodes)-2)
    bench_add(.store_plan_edges,len(p.edges))
    p.ready=true
    return
}

// Allocate bits only for portions of the fact space actually visited by
// this invocation. Sparse, widely separated visits switch to the ordinary
// state set once the per-query directory and pages reach the storage cap.
Store_Visit_Page :: [16]u64
STORE_VISIT_BITS :: 64*len(Store_Visit_Page)
Store_Walk :: struct {
    queue:[dynamic][2]i32,
    open:[]bool, narrow:bool,
    pages:[][]^Store_Visit_Page,
    bytes:int, overflow:Cleanup_State_Set,
    plan:^Cleanup_Store_Plan, use_common:bool,
}

store_enqueue :: #force_inline proc(w:^Store_Walk,entry,id:i32) {
    if w.use_common && w.plan.nodes[id].covered { return }
    if w.open[id] && (w.narrow || entry==0) { return }
    if entry==0 { w.open[id]=true }
    else {
        frame:=w.plan.nodes[entry].frame
        pages:=w.pages[frame]
        slot:=id/STORE_VISIT_BITS
        page:=pages[slot] if pages!=nil else nil
        if page==nil && w.bytes<48*1024*1024 {
            if pages==nil {
                pages=make([]^Store_Visit_Page,(len(w.open)+STORE_VISIT_BITS-1)/STORE_VISIT_BITS)
                w.pages[frame]=pages
                w.bytes+=len(pages)*size_of(^Store_Visit_Page)
            }
            page=new(Store_Visit_Page); pages[slot]=page
            w.bytes+=size_of(Store_Visit_Page)
        }
        if page!=nil {
            word:=&page[(id%STORE_VISIT_BITS)/64]
            bit:=u64(1)<<uint(id%64)
            if word^ & bit!=0 { return }
            word^|=bit
        } else if !cleanup_state_insert(&w.overflow,int(entry),int(id)) { return }
    }
    append(&w.queue,[2]i32{entry,id})
}

// Use the same FIFO order as cleanup_flow, including open-frame subsumption
// at 4096 and observations already enqueued when the budget expires. Calls
// and exits rendezvous only on the exact (callee entry, call site) pair.
cleanup_store_origins :: proc(idx:^Cleanup_Index,p:^Cleanup_Store_Plan,seeds:[]int,use_common:bool,
                              limit:=CLEANUP_FLOW_LIMIT,reuse:^[dynamic][2]i32=nil)->(out:Cleanup_Origins,limited:bool,visited:int) {
    start:=bench_now(); defer bench_end(.flow_tasks,start)
    allocator:=context.allocator
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,heap,heap)
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    w:=Store_Walk{plan=p,use_common=use_common}
    if reuse!=nil { w.queue=reuse^; clear(&w.queue) }
    else { w.queue.allocator=heap }
    cleanup_state_set_init(&w.overflow,heap)
    defer {
        if reuse!=nil { reuse^=w.queue } else { delete(w.queue) }
        cleanup_state_set_destroy(&w.overflow)
    }
    for seed in seeds {
        id:=p.seeds[seed]; if id==0 { continue }
        if w.open==nil {
            w.open=make([]bool,len(p.nodes))
            w.pages=make([][]^Store_Visit_Page,p.frames+1)
        }
        store_enqueue(&w,0,id)
    }
    Pair :: struct { waiting,exits:[dynamic]i32 }
    pairs:[]^Pair
    if len(w.queue)>0 { pairs=make([]^Pair,len(p.sites)) }
    callers:map[int][dynamic]Cleanup_Caller
    processed,edges:=0,0
    defer {
        bench_add(.flow_states,processed); bench_add(.flow_edges,edges)
        bench_add(.store_plan_states,processed)
    }
    for head:=0;head<len(w.queue);head+=1 {
        if head%1024==0 && cleanup_stopping(idx) { return {limited=true},true,0 }
        if head>=min(limit,CLEANUP_FLOW_LIMIT) { bench_add(.flow_limits,1); limited=true; break }
        if head==4096 { w.narrow=true }
        when MEMORY_BENCH { processed+=1 }
        entry,id:=w.queue[head][0],w.queue[head][1]
        node:=p.nodes[id]
        if entry!=0 {
            if w.narrow && w.open[id] { continue }
            if node.shared { store_enqueue(&w,0,id); continue }
        }
        arcs:=p.edges[node.first:p.nodes[id+1].first]
        when MEMORY_BENCH { edges+=len(arcs) }
        for edge in arcs {
            target,call:=edge.to,edge.call
            if call==0 { store_enqueue(&w,entry,target) }
            else if call>0 {
                _,list,_,_:=map_entry(&callers,p.nodes[target].fact)
                append(list,Cleanup_Caller{p.nodes[entry].fact,int(p.sites[call])})
                store_enqueue(&w,target,target)
                if pairs[call]==nil { pairs[call]=new(Pair) }
                pair:=pairs[call]
                append(&pair.waiting,entry)
                for exit in pair.exits { store_enqueue(&w,entry,exit) }
            } else if entry==0 { store_enqueue(&w,0,target) }
            else {
                // An exit without a corresponding entry edge anywhere in
                // this slice can never resume a closed invocation.
                routes:=p.routes[p.nodes[entry].frame]
                route:=routes.single
                if route>0 {
                    if p.sites[route]!= -call { continue }
                } else {
                    if routes.sites & (u64(1)<<uint((-call)&63))==0 { continue }
                    route=p.calls[{entry,-call}]
                    if route==0 { continue }
                }
                if pairs[route]==nil { pairs[route]=new(Pair) }
                pair:=pairs[route]
                append(&pair.exits,target)
                for parent in pair.waiting { store_enqueue(&w,parent,target) }
            }
        }
    }
    collect:=bench_now(); defer bench_end(.store_collect,collect)
    visited=len(w.queue)
    out.frames=make(map[int][dynamic]int,allocator)
    out.parents=make(map[int][]Cleanup_Caller,allocator)
    pending:[dynamic]int
    for state,i in w.queue {
        if i%4096==0 && cleanup_stopping(idx) { return {limited=true},true,0 }
        a:=p.nodes[state[1]].allocation
        if a==0 { continue }
        frame:=p.nodes[state[0]].fact
        _,list,_,_:=map_entry(&out.frames,int(a)-1)
        list.allocator=allocator; append(list,frame)
        if frame!=0 { append(&pending,frame) }
    }
    cleanup_origin_parents(&out,&pending,callers,allocator)
    return
}
