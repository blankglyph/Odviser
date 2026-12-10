package engine

import "core:mem"

// Amortize preparation over stores that already required substantial work.
CLEANUP_STORE_TRIGGER_WORK :: 250_000
// The preparation query must finish below the ordinary flow limit. Its
// closure contains every individual store query, so skipping the interior
// of an invocation cannot hide an individual query's work-limit diagnostic.
CLEANUP_STORE_PREPARE_LIMIT :: CLEANUP_FLOW_LIMIT / 4

// Within a matched invocation, the reachable facts depend only on its entry
// fact. Only its callers and the unmatched portion of the walk vary by store.
Cleanup_Store_Frame :: struct {
    children:[dynamic]Cleanup_Caller, // {callee entry fact, originating call}
    shared:[dynamic]int, allocations:[dynamic]int,
}
Cleanup_Store_Summaries :: struct {
    seeds:map[int]i32, rows:[]i32, edges:[dynamic]i32,
    hits:[dynamic]Cleanup_Store_Hit, parents:map[int][dynamic]Cleanup_Store_Parent,
    ready:bool,
}
Cleanup_Store_Hit :: struct { node:i32, allocation,frame:int }
Cleanup_Store_Parent :: struct { node:i32, caller:Cleanup_Caller }

// Use exactly the origin facts, role filter, and remaining seeds of the
// individual backwards queries. An incomplete preparation is discarded.
cleanup_index_store_frames :: proc(s:^Cleanup_Search,owners:[]Memory_Owner,first_store:int,options:Cleanup_Flow_Options,
                                   summaries:^Cleanup_Store_Summaries,out:mem.Allocator) {
    seeds:[dynamic]int
    for &owner,i in owners {
        first:=first_store if i==0 else 0
        for si in owner.stores[first:] { memory_value_seeds(&seeds,s.index.stores[si].value) }
    }
    prepare:=options
    query:=Cleanup_Origin_Query{facts=options.origins.facts,allocator=out,prepare_stores=summaries}
    prepare.origins=&query
    probe:=Cleanup_Search{index=s.index,first_state=s.first_state}
    _=cleanup_flow(&probe,s.index.backward,seeds[:],prepare,CLEANUP_STORE_PREPARE_LIMIT)
}

cleanup_prepare_store_summaries :: proc(s:^Cleanup_Store_Summaries,f:^Cleanup_Flow_State,idx:^Cleanup_Index,q:^Cleanup_Origin_Query,seeds:[]int) {
    frames:map[int]Cleanup_Store_Frame
    exits:map[[2]int][dynamic]int
    for state,i in f.work {
        if i%1024==0 && cleanup_stopping(idx) { return }
        frame,fact:=state[0],state[1]
        if frame==0 { continue }
        if allocation,ok:=q.facts[fact]; ok {
            _,info,_,_:=map_entry(&frames,frame); append(&info.allocations,allocation)
        }
        if idx.shared[cleanup_fact_value(fact)] {
            _,info,_,_:=map_entry(&frames,frame); append(&info.shared,fact)
        }
    }
    for target,callers in f.callers {
        if cleanup_stopping(idx) { return }
        for c in callers {
            if c.entry!=0 {
                _,info,_,_:=map_entry(&frames,c.entry); append(&info.children,{target,c.call})
            }
        }
    }
    for frame,returns in f.returns {
        if cleanup_stopping(idx) { return }
        for r in returns {
            _,list,_,_:=map_entry(&exits,[2]int{frame,r.call})
            append(list,r.target)
        }
    }
    // An open fact has a negative key. A closed invocation has a positive
    // entry fact. The completed union bounds the number of rows well below
    // the range of i32, independently of the size of the index's fact IDs.
    ids:map[int]i32
    keys:[dynamic]int
    for state,i in f.work {
        if i%1024==0 && cleanup_stopping(idx) { return }
        frame,fact:=state[0],state[1]
        if frame!=0 && frame!=fact { continue }
        key:=-fact if frame==0 else frame
        ids[key]=i32(len(keys)); append(&keys,key)
    }
    s.seeds=make(map[int]i32,q.allocator)
    for seed in seeds {
        node,eligible:=ids[-seed]
        s.seeds[seed]=node if eligible else -1
    }
    s.rows=make([]i32,len(keys)+1,q.allocator)
    s.edges.allocator=q.allocator; s.hits.allocator=q.allocator
    s.parents=make(map[int][dynamic]Cleanup_Store_Parent,q.allocator)
    // Keep the source row of each call. A later query can recover all of
    // its callers by intersecting these rows with its own visited set.
    add :: proc(s:^Cleanup_Store_Summaries,ids:map[int]i32,from:i32,frame,key,call:int) {
        target,ok:=ids[key]; if !ok || len(s.edges)>CLEANUP_STORE_PREPARE_LIMIT { return }
        append(&s.edges,target)
        if call!=0 {
            _,list,_,_:=map_entry(&s.parents,key); list.allocator=s.edges.allocator
            append(list,Cleanup_Store_Parent{from,{frame,call}})
        }
    }
    for key,i in keys {
        if i%1024==0 && cleanup_stopping(idx) { return }
        node:=i32(i)
        if key>0 {
            info:=frames[key]
            for ai in info.allocations { append(&s.hits,{node,ai,key}) }
            for child in info.children { add(s,ids,node,key,child.entry,child.call) }
            for shared in info.shared { add(s,ids,node,key,-shared,0) }
        } else {
            fact:= -key; layer:=fact%CLEANUP_LAYERS
            if ai,ok:=q.facts[fact]; ok { append(&s.hits,{node,ai,0}) }
            window:=cleanup_edges(idx.backward,cleanup_fact_value(fact))
            for arc in window.arcs {
                edge:=cleanup_bound(window,arc)
                target:=cleanup_fact(edge.to,layer)
                if edge.call>0 {
                    // Enter the callee for its allocation and caller evidence.
                    // Only its exits through this call resume in the open frame.
                    add(s,ids,node,0,target,edge.call)
                    returns:=exits[{target,edge.call}]
                    for exit in returns { add(s,ids,node,0,-exit,0) }
                } else if edge.call<0 { add(s,ids,node,0,-target,0) }
                else {
                    layers,count:=cleanup_layers_after(edge.kind,layer,true)
                    for j in 0..<count { add(s,ids,node,0,-cleanup_fact(edge.to,layers[j]),0) }
                }
            }
        }
        if len(s.edges)>CLEANUP_STORE_PREPARE_LIMIT { return }
        s.rows[i+1]=i32(len(s.edges))
    }
    s.ready=true
}

// Only calls issued by a state this store reaches can be its evidence.
cleanup_query_store_frames :: proc(q:^Cleanup_Origin_Query,idx:^Cleanup_Index,seeds:[]int) -> bool {
    s:=q.store_frames
    for seed in seeds { if seed not_in s.seeds { return false } }
    seen:=make([]bool,len(s.rows)-1)
    work:[dynamic]i32
    enqueue :: proc(work:^[dynamic]i32,seen:[]bool,node:i32) {
        if !seen[node] { seen[node]=true; append(work,node) }
    }
    for seed in seeds { if node:=s.seeds[seed]; node>=0 { enqueue(&work,seen,node) } }
    for head:=0;head<len(work);head+=1 {
        if head%1024==0 && cleanup_stopping(idx) { q.result={}; return true }
        node:=work[head]
        for next in s.edges[s.rows[node]:s.rows[node+1]] { enqueue(&work,seen,next) }
    }
    q.visited=len(work)
    out:=&q.result
    out.frames=make(map[int][dynamic]int,q.allocator)
    out.parents=make(map[int][]Cleanup_Caller,q.allocator)
    pending:[dynamic]int
    for hit in s.hits {
        if !seen[hit.node] { continue }
        _,list,_,_:=map_entry(&out.frames,hit.allocation); list.allocator=q.allocator; append(list,hit.frame)
        if hit.frame!=0 { append(&pending,hit.frame) }
    }
    for head:=0;head<len(pending);head+=1 {
        frame:=pending[head]; if frame in out.parents { continue }
        list:=make([dynamic]Cleanup_Caller,q.allocator)
        parents:=s.parents[frame]
        for p in parents {
            if !seen[p.node] { continue }
            append(&list,p.caller)
            if p.caller.entry!=0 { append(&pending,p.caller.entry) }
        }
        out.parents[frame]=list[:]
    }
    return true
}
