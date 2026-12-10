package engine

import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:sync"
import "core:thread"

// What a scope needs to know about one outcome's evidence path. A path does
// not depend on the scope, so each one is traced once for the whole index.
Memory_Scope_Step :: struct {
    site,call:int, // an index in Memory_Scope_Traces.sites, and a call site
    crosses:bool,  // the value itself passes here, unlike an allocator or condition
}
Memory_Scope_Trace :: struct { first,count:int, ready,limited:bool }
Memory_Scope_Traces :: struct {
    rows:[]Memory_Scope_Trace, // every outcome, in allocation order
    steps:[dynamic]Memory_Scope_Step,
    sites:[dynamic]Memory_Scope_Site, ids:map[Memory_Scope_Site]int,
}
Memory_Scope_Progress :: struct { completed,total:int } // read with atomics while a projection runs
Memory_Scope_Job :: struct { selection:Memory_Evidence_Selection, trace:int }

delete_memory_scope_traces :: proc(t:^Memory_Scope_Traces) {
    delete(t.rows,runtime.heap_allocator()); delete(t.steps); delete(t.sites); delete(t.ids)
    t^={}
}

@(private="file")
Trace_Step :: struct { site:Memory_Scope_Site, call:int, crosses:bool }
@(private="file")
Trace_Row :: struct { worker:^Trace_Worker, first,count:int, limited:bool }
@(private="file")
Trace_Batch :: struct { lookup:^Memory_Evidence_Index, jobs:[]Memory_Scope_Job, rows:[]Trace_Row, next:int, progress:^Memory_Scope_Progress }
@(private="file")
Trace_Worker :: struct { batch:^Trace_Batch, steps:[dynamic]Trace_Step }

@(private="file")
trace_worker :: proc(w:^Trace_Worker) {
    b:=w.batch
    // Reuse committed pages between paths. Returning several megabytes to the
    // system after each one costs more than many of the searches.
    // Only the first block is kept, so reserve more than one path can use.
    scratch:virtual.Arena
    _=virtual.arena_init_growing(&scratch,64*mem.Megabyte); defer virtual.arena_destroy(&scratch)
    for !cleanup_stopping(b.lookup.index) {
        i:=sync.atomic_add(&b.next,1)
        if i>=len(b.jobs) { break }
        virtual.arena_free_all(&scratch)
        context.allocator=virtual.arena_allocator(&scratch)
        path:=memory_evidence(b.lookup,b.jobs[i].selection,reuse=context.allocator)
        b.rows[i]={w,len(w.steps),len(path.steps),path.stop==.Search_Limit}
        for step in path.steps {
            append(&w.steps,Trace_Step{memory_scope_key(step.site),step.call,step.kind!=.Allocator && step.kind!=.Condition})
        }
        if b.progress!=nil { sync.atomic_add(&b.progress.completed,1) }
    }
}

memory_scope_trace :: proc(lookup:^Memory_Evidence_Index,traces:^Memory_Scope_Traces,jobs:[]Memory_Scope_Job,outcomes:int,progress:^Memory_Scope_Progress) {
    heap:=runtime.heap_allocator(); context.allocator=heap
    if traces.rows==nil { traces.rows=make([]Memory_Scope_Trace,outcomes) }
    if progress!=nil { sync.atomic_store(&progress.completed,0); sync.atomic_store(&progress.total,len(jobs)) }
    if len(jobs)==0 { return }
    batch:=Trace_Batch{lookup=lookup,jobs=jobs,progress=progress,rows=make([]Trace_Row,len(jobs))}
    defer delete(batch.rows)
    workers:=make([]Trace_Worker,memory_workers(len(jobs),16,64)); defer delete(workers)
    threads:[dynamic]^thread.Thread; defer delete(threads)
    for &w in workers { w.batch=&batch; w.steps=make([dynamic]Trace_Step) }
    for &w in workers[1:] {
        t:=thread.create(proc(t:^thread.Thread) { trace_worker((^Trace_Worker)(t.data)) })
        if t==nil { break }
        t.data=&w; append(&threads,t); thread.start(t)
    }
    trace_worker(&workers[0])
    for t in threads { thread.join(t); thread.destroy(t) }

    // Intern sites in input order, independent of which reader won each job.
    // Offsets survive growth of the worker's steps buffer until the join.
    defer for &w in workers { delete(w.steps) }
    if cleanup_stopping(lookup.index) { return }
    for row,i in batch.rows {
        traces.rows[jobs[i].trace]={first=len(traces.steps),count=row.count,ready=true,limited=row.limited}
        for step in row.worker.steps[row.first:][:row.count] {
            id,known:=traces.ids[step.site]
            if !known { id=len(traces.sites); append(&traces.sites,step.site); traces.ids[step.site]=id }
            append(&traces.steps,Memory_Scope_Step{id,step.call,step.crosses})
        }
    }
}
