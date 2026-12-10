package engine

import "base:runtime"
import "core:mem"

Memory_Name_Request :: struct { allocation:int, results:[]int }

// Up to 64 independent plain backward slices. Each bit is one whole
// query, including every named return slot for that allocation. This
// graph ignores roles and calls just like memory_graph_slice. Only the
// subsequent, independent matched walk is allowed to establish a name.
memory_name_slices :: proc(idx:^Cleanup_Index,requests:[]Memory_Name_Request)->[]u64 {
    assert(len(requests)<=64)
    masks:=make([]u64,idx.next+1)
    // Kosaraju's two passes. Record finish order over the reachable
    // subgraph only. Explicit stacks also handle long chains and cycles.
    Visit :: enum u8 { Unseen, Found, Assigned }
    state:=make([]Visit,len(masks))
    Frame :: struct { value,next:int }
    stack:[dynamic]Frame
    order:=[dynamic]int{}
    work:=0
    for request,i in requests {
        for root in request.results {
            if root==0 { continue }
            masks[root]|=u64(1)<<uint(i)
            if state[root]!=.Unseen { continue }
            state[root]=.Found; append(&stack,{root,0})
            for len(stack)>0 {
                work+=1
                if work%4096==0 && cleanup_stopping(idx) { return nil }
                top:=&stack[len(stack)-1]
                edges:=cleanup_edges(idx.backward,top.value)
                if top.next==len(edges.arcs) {
                    append(&order,top.value); pop(&stack)
                    continue
                }
                next:=cleanup_at(edges,top.next).to; top.next+=1
                if state[next]==.Unseen { state[next]=.Found; append(&stack,{next,0}) }
            }
        }
    }
    bench_add(.name_slice_values,len(order))
    // On the transposed graph every outgoing neighbor in the union
    // belongs either to this component or to one already solved. All
    // vertices in a component have exactly the same membership mask.
    component:[dynamic]int
    for len(order)>0 {
        root:=pop(&order)
        if state[root]==.Assigned { continue }
        if cleanup_stopping(idx) { return nil }
        clear(&component); append(&component,root); state[root]=.Assigned
        bits:=masks[root]
        for head:=0;head<len(component);head+=1 {
            if head%4096==0 && cleanup_stopping(idx) { return nil }
            window:=cleanup_edges(idx.forward,component[head])
            for arc in window.arcs {
                next:=cleanup_bound(window,arc).to
                if state[next]==.Unseen { continue }
                bits|=masks[next]
                if state[next]==.Found { state[next]=.Assigned; append(&component,next) }
            }
        }
        for value in component { masks[value]=bits }
    }
    return masks
}

memory_apply_names :: proc(idx:^Cleanup_Index,outcomes:[]Memory_Outcome,reached:Cleanup_Reached) {
    for &x in outcomes {
        if x.call==0 || x.result=="_" { continue }
        extra:=idx.additional_results[x.call]
        for j in 0..=len(extra) {
            id:=x.call if j==0 else extra[j-1]
            name:=idx.call_result_names[id]
            if name!="" && name!="_" && cleanup_reached(reached,id) { x.result=name; break }
        }
    }
}

// A retry preserves the original seed, edge order, queue and limit. The
// observation filter only reduces the returned map, never the traversal.
memory_name_retries :: proc(s:^Cleanup_Search,o:^Memory_Overview,requests:[]Memory_Name_Request,work:^mem.Dynamic_Arena) {
    if len(requests)==0 { return }
    idx:=s.index
    heap:=runtime.heap_allocator()
    batch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&batch,heap,heap); defer mem.dynamic_arena_destroy(&batch)
    observed:=make([]bool,idx.next+1,heap); defer delete(observed,heap)
    for r in requests { for id in r.results { observed[id]=true } }
    mem.dynamic_arena_reset(work)
    // Only the filtered reached maps must survive until publication. Release
    // every reader's output before constructing the next set of masks.
    outputs:=make([]mem.Dynamic_Arena,min(64,memory_worker_ceiling()),heap)
    defer delete(outputs,heap)
    for &arena in outputs { mem.dynamic_arena_init(&arena,heap,heap) }
    defer for &arena in outputs { mem.dynamic_arena_destroy(&arena) }
    for start:=0;start<len(requests);start+=64 {
        if cleanup_stopping(idx) { return }
        begin:=bench_now(); defer bench_end(.named_results,begin)
        mem.dynamic_arena_reset(&batch)
        context.allocator=mem.dynamic_arena_allocator(&batch)
        rows:=requests[start:min(len(requests),start+64)]
        timer:=bench_now()
        inputs:=Memory_Search_Inputs{index=idx,observed=observed}
        if len(rows)>1 { inputs.name_masks=memory_name_slices(idx,rows) }
        else { inputs.to_result=memory_graph_slice(idx.backward,rows[0].results,idx.next,measure_names=true) }
        if cleanup_stopping(idx) { return }
        bench_end(.name_slice,timer)
        tasks:=make([]Memory_Search_Task,len(rows))
        seeds:=make([]int,len(rows))
        for r,i in rows {
            when #config(ODVISER_VERIFY_OUTCOMES,false) {
                direct:=memory_graph_slice(idx.backward,r.results,idx.next)
                for present,value in direct {
                    if inputs.name_masks!=nil { assert(present==(inputs.name_masks[value] & (u64(1)<<uint(i))!=0)) }
                    else { assert(present==inputs.to_result[value]) }
                }
            }
            seeds[i]=cleanup_fact(idx.allocations[r.allocation].value,1)
            tasks[i]={query=.Name,seeds=seeds[i:i+1]}
        }
        retries:=memory_run_searches(&inputs,tasks,outputs,s.first_state,nil)
        if cleanup_stopping(idx) { return }
        for r,i in rows {
            retry:=retries[i]
            s.limited=s.limited || retry.limited
            if retry.limited { bench_add(.name_flow_limits,1) }
            memory_apply_names(idx,o.allocations[r.allocation].outcomes[:],retry.reached)
        }
        for &arena in outputs { mem.dynamic_arena_reset(&arena) }
    }
}
