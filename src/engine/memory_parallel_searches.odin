package engine

import "base:runtime"
import "core:mem"
import "core:os"
import "core:slice"
import "core:sync"
import "core:thread"

// Memory overview runs many cleanup_flow searches that read only the index
// and their own seeds: one or two per allocator, and one per owner store.
// On large projects these searches account for most of the analysis, and
// many reach the flow limit. Run independent searches on up to three
// workers; callers apply the results in their original order, exactly as if
// the searches had run one after another.
Memory_Search_Query :: enum {
    Reach,  // an allocator's matched inputs and everything its allocations reach
    Strict, // the same search without allocations that record their own allocator
    Values, // allocations that leave through a procedure result
    Store,  // allocations that reach an owner store
}
Memory_Search_Task :: struct {
    query:Memory_Search_Query, seeds:[]int,
    owner:int,    // the caller's group or store
    advance:bool, // report one unit of progress when this task finishes
}
Memory_Search_Result :: struct {
    origins:Cleanup_Origins, // Reach: matched allocator inputs, with their own limit flag. Store: reaching allocations
    reached:Cleanup_Reached,
    limited:bool, // the reach, strict, values or store search reached its work limit
}
Memory_Search_Inputs :: struct {
    index:^Cleanup_Index,
    allocates,strict_allocates:map[int][dynamic]int,
    allocator_facts,store_facts:map[int]int,
    to_site,strict_relevant,to_result,observed:[]bool,
    allocator_plan:Memory_Allocator_Plan,
    store_roles:[]u8,
    common:^Cleanup_Common_Origins,
    store_plan:^Cleanup_Store_Plan,
}

@(private="file")
Memory_Search_Job :: struct {
    inputs:^Memory_Search_Inputs, tasks:[]Memory_Search_Task, results:[]Memory_Search_Result,
    next:int, progress:^Memory_Progress,
}
@(private="file")
Memory_Search_Worker :: struct { job:^Memory_Search_Job, output:^mem.Dynamic_Arena, first_state:[]int, owns_first_state:bool }

// One output arena per possible worker. Results stay valid until the caller
// destroys these arenas.
memory_search_worker_count :: proc() -> int {
    when ODIN_OS==.JS { return 1 }
    else { return clamp(os.get_processor_core_count()-1,1,3) }
}

// The first worker runs on this thread and reuses first_state. The results
// array uses the context allocator.
memory_run_searches :: proc(inputs:^Memory_Search_Inputs,tasks:[]Memory_Search_Task,outputs:[]mem.Dynamic_Arena,
                            first_state:[]int,progress:^Memory_Progress) -> []Memory_Search_Result {
    job:=Memory_Search_Job{inputs=inputs,tasks=tasks,results=make([]Memory_Search_Result,len(tasks)),progress=progress}
    if len(tasks)==0 { return job.results }
    count:=clamp(len(tasks),1,len(outputs))
    workers:=make([]Memory_Search_Worker,count)
    defer delete(workers)
    for &w,i in workers { w={job=&job,output=&outputs[i]} }
    workers[0].first_state=first_state
    threads:[dynamic]^thread.Thread
    defer delete(threads)
    batch_clock:=bench_now()
    for &w in workers[1:] {
        t:=thread.create(proc(t:^thread.Thread) { memory_search_worker((^Memory_Search_Worker)(t.data)) })
        if t==nil { break }
        t.data=&w; append(&threads,t); thread.start(t)
    }
    memory_search_worker(&workers[0])
    for t in threads { thread.join(t); thread.destroy(t) }
    bench_end(.search_batch,batch_clock)
    when MEMORY_BENCH { bench_add(.search_slots_ns,int(bench_now()-batch_clock)*(1+len(threads))) }
    for w in workers { if w.owns_first_state { delete(w.first_state,runtime.heap_allocator()) } }
    return job.results
}

@(private="file")
memory_search_worker :: proc(w:^Memory_Search_Worker) {
    job:=w.job
    inputs:=job.inputs
    idx:=inputs.index
    context.allocator=mem.dynamic_arena_allocator(w.output)
    queue:=make([dynamic][2]i32,runtime.heap_allocator())
    defer delete(queue)
    for {
        i:=sync.atomic_add(&job.next,1)
        if i>=len(job.tasks) || cleanup_stopping(idx) { return }
        task:=job.tasks[i]
        // Compiled stores have their own compact visited set. The fallback
        // and the differential oracle still require the full state vector.
        compiled:=task.query==.Store && inputs.store_plan!=nil && inputs.store_plan.ready
        if w.first_state==nil && (!compiled || #config(ODVISER_VERIFY_STORE_PLAN,false)) {
            w.first_state=make([]int,idx.next+1,runtime.heap_allocator()); w.owns_first_state=true
        }
        task_clock:=bench_now()
        r:=&job.results[i]
        search:=Cleanup_Search{index=idx,first_state=w.first_state}
        switch task.query {
        case .Reach:
            r.origins=memory_origins(&search,task.seeds,inputs.allocator_facts,allocator_inputs=inputs.to_site,profile=.Origins,owner=task.owner)
            search.limited=false
            r.reached=cleanup_flow(&search,idx.forward,task.seeds,{allocates=inputs.allocates,relevant=inputs.to_site,observations=inputs.observed,
                plan=inputs.allocator_plan,mask=ALLOCATOR_SITE},profile=.Reach,owner=task.owner)
        case .Strict:
            r.reached=cleanup_flow(&search,idx.forward,task.seeds,{allocates=inputs.strict_allocates,relevant=inputs.strict_relevant,observations=inputs.observed,
                plan=inputs.allocator_plan,mask=ALLOCATOR_STRICT},profile=.Strict,owner=task.owner)
        case .Values:
            r.reached=cleanup_flow(&search,idx.forward,task.seeds,{relevant=inputs.to_result,observations=inputs.observed,
                plan=inputs.allocator_plan,mask=ALLOCATOR_RESULT},profile=.Values,owner=task.owner)
        case .Store:
            query:=Cleanup_Origin_Query{facts=inputs.store_facts,allocator=context.allocator}
            opts:=Cleanup_Flow_Options{backward=true,roles=inputs.store_roles,origins=&query}
            applies:=cleanup_common_applies(inputs.common,task.seeds)
            if applies { opts.covered=inputs.common.covered }
            if plan:=inputs.store_plan; plan!=nil && plan.ready {
                when MEMORY_BENCH { bench_seeds(task.seeds,opts,CLEANUP_FLOW_LIMIT) }
                result,limited,visited:=cleanup_store_origins(idx,plan,task.seeds,applies,reuse=&queue)
                r.origins=result; search.limited=limited
                when #config(ODVISER_VERIFY_STORE_PLAN,false) {
                    // The ordinary matched walk remains the fallback and the
                    // differential oracle. Never time this as an optimized run.
                    reference:=Cleanup_Search{index=idx,first_state=w.first_state}
                    _=cleanup_flow(&reference,idx.backward,task.seeds,opts)
                    if cleanup_stopping(idx) { return }
                    assert(reference.limited==limited && query.visited==visited)
                    assert(len(result.frames)==len(query.result.frames) && len(result.parents)==len(query.result.parents))
                    for k,v in query.result.frames { assert(k in result.frames && slice.equal(result.frames[k][:],v[:])) }
                    for k,v in query.result.parents { assert(k in result.parents && slice.equal(result.parents[k],v)) }
                }
            } else {
                _=cleanup_flow(&search,idx.backward,task.seeds,opts)
                r.origins=query.result
            }
        }
        r.limited=search.limited
        bench_end(.search_tasks,task_clock)
        if task.advance { memory_progress_advance(job.progress) }
    }
}
