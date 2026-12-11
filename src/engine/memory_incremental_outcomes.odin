package engine

import "core:hash/xxhash"
import "core:mem"
import "core:slice"

// One procedure invocation projected onto the ordered frame sets consumed
// by memory_trace_outcomes. No pointers, source text or predicate IDs survive.
Memory_Procedure_Answer :: struct {
    input:u64,
    dependencies:[]int,
    reads:[][2]int, // (-1, entry) caller row or (role, frame) parent row
    outcomes:[]Memory_Stored_Outcome,
}
Memory_Stored_Outcome :: struct {
    call:int, fate:Memory_Fate, discard:bool,
    path:[]int,
}
Memory_Procedure_Query :: struct {
    idx:^Cleanup_Index,
    callers:map[int][dynamic]int,
    graphs:Memory_Trace_Graphs,
    input:u64,
    fields:[5]int,
    initial:Memory_Trace_Frames,
    reads:[dynamic][2]int,
    active:bool,
}

memory_procedure_dependencies :: proc(w:^Memory_Witness,q:^Memory_Procedure_Query,reads:[][2]int)->bool {
    if !memory_witness(w,..q.fields[:]) { return false }
    for frames,role in q.initial {
        graph:=q.graphs[role]
        if !memory_witness(w,len(frames),int(graph!=nil),int(graph!=nil && graph.limited)) ||
           !memory_witness(w,..frames) { return false }
    }
    work:=0
    for &read in reads {
        role,id:=read[0],read[1]
        if !memory_witness(w,role,id) { return false }
        if role== -1 {
            incoming:=q.callers[id]
            count:=len(incoming)
            work+=count
            if work>65536 || cleanup_stopping(q.idx) { return false }
            if !memory_witness(w,count) { return false }
            for call in incoming {
                // Guards can intern decisions and consume a shared budget.
                // Never bypass those effects, even if the result looks equal.
                if _,selected:=q.idx.target_selection[{call,id}]; selected { return false }
                discard:=call in q.idx.discarded_results
                for value in q.idx.additional_results[call] {
                    if q.idx.discarded_results[value]==call { discard=true; break }
                }
                fields:=[3]int{call,q.idx.call_sites[call].entry,int(discard)}
                if !memory_witness(w,..fields[:]) { return false }
            }
        } else {
            if role<0 || role>=len(q.graphs) { return false }
            graph:=q.graphs[Memory_Fate_Trace(role)]
            if graph==nil { return false }
            parents:=graph.parents[id]
            work+=len(parents)
            if work>65536 { return false }
            if !memory_witness(w,len(parents)) { return false }
            for parent in parents { if !memory_witness(w,parent.entry,parent.call) { return false } }
        }
    }
    return !w.checking || w.at==len(w.prior)
}

memory_procedure_read :: proc(q:^Memory_Procedure_Query,entry:int,frames:Memory_Trace_Frames) {
    if !q.active { return }
    append(&q.reads,[2]int{-1,entry})
    for list,role in frames {
        if len(list)>4096-len(q.reads) { q.active=false; return }
        for frame in list {
            if frame!=0 { append(&q.reads,[2]int{int(role),frame}) }
        }
    }
}

memory_procedure_lookup :: proc(q:^Memory_Procedure_Query,entry,group:int,kind:Memory_Allocator_Kind,individual,show:bool,
                                initial:Memory_Trace_Frames,retain:mem.Allocator,cache:^Memory_Trace_Cache)->([]Memory_Outcome,bool) {
    inc:=q.idx.increment
    inc.traces+=1
    bench_add(.incremental_procedures,1)
    fields:=[5]int{entry,group,int(kind),int(individual),int(show)}
    h:=xxhash.XXH64(mem.ptr_to_bytes(&fields))
    for frames,role in initial {
        graph:=q.graphs[role]
        shape:=[3]int{len(frames),int(graph!=nil),int(graph!=nil && graph.limited)}
        h=xxhash.XXH64(mem.ptr_to_bytes(&shape),h)
        if len(frames)>0 { h=xxhash.XXH64(mem.slice_to_bytes(frames),h) }
    }
    q.input=h; q.fields=fields; q.initial=initial
    q.active=inc.answer_space>0
    r:=inc.answers[h]
    if r==nil { return nil,false }
    w:=Memory_Witness{checking=true,prior=r.dependencies}
    if !memory_procedure_dependencies(&w,q,r.reads) { return nil,false }
    out:=make([]Memory_Outcome,len(r.outcomes))
    for x,i in r.outcomes {
        item:=Memory_Outcome{allocator=group,call=x.call,fate=x.fate}
        if x.discard { item.result="_" }
        for j:=len(x.path)-1;j>=0;j-=1 {
            if len(x.path)==1 {
                item.path=new(Memory_Call_Path,retain)
                item.path.call=x.path[j]
            } else { item.path=memory_trace_path(cache,x.path[j],item.path,retain) }
        }
        out[i]=item
    }
    inc.trace_hits+=1
    bench_add(.incremental_procedure_hits,1)
    memory_admit_answer(inc,r^)
    return out,true
}

memory_admit_answer :: proc(inc:^Memory_Increment,r:Memory_Procedure_Answer) {
    if r.input in inc.present { return }
    cost:=1+len(r.reads)+len(r.outcomes)
    for x in r.outcomes { cost+=len(x.path) }
    if cost>inc.answer_space { return }
    inc.answer_space-=cost
    context.allocator=mem.dynamic_arena_allocator(&inc.arena)
    inc.present[r.input]=true
    append(&inc.current.procedures,r)
}

memory_procedure_save :: proc(q:^Memory_Procedure_Query,result:[]Memory_Outcome) {
    inc:=q.idx.increment
    if q.input in inc.present || len(result)==0 { return }
    count:=1+len(q.reads)+len(result)
    for x in result {
        if x.limited { return }
        for p:=x.path;p!=nil;p=p.outer { count+=1 }
    }
    if count>inc.answer_space { return }
    w:=Memory_Witness{limit=32*count}
    if !memory_procedure_dependencies(&w,q,q.reads[:]) { return }
    context.allocator=mem.dynamic_arena_allocator(&inc.arena)
    r:=Memory_Procedure_Answer{input=q.input,dependencies=slice.clone(w.words[:]),reads=slice.clone(q.reads[:]),outcomes=make([]Memory_Stored_Outcome,len(result))}
    for x,i in result {
        depth:=0
        for p:=x.path;p!=nil;p=p.outer { depth+=1 }
        item:=Memory_Stored_Outcome{call=x.call,fate=x.fate,discard=x.result=="_",path=make([]int,depth)}
        j:=0
        for p:=x.path;p!=nil;p=p.outer { item.path[j]=p.call; j+=1 }
        r.outcomes[i]=item
    }
    memory_admit_answer(inc,r)
}
