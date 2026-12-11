package engine

import ast "core:odin/ast"
import "core:strings"

// Context values are copied, passed and returned like ordinary Odin records.
// Only these two fields select storage for the operations in the review.
CLEANUP_CONTEXT_TYPE :: "base:runtime::Context"

cleanup_implicit_context_field :: proc(x:^ast.Expr) -> string {
    field,ok:=ast.unparen_expr(x).derived.(^ast.Selector_Expr); if !ok { return "" }
    if _,implicit:=ast.unparen_expr(field.expr).derived.(^ast.Implicit); implicit { return field.field.name }
    return ""
}

cleanup_context_value :: proc(r:^Cleanup_Reader,fields:Cleanup_Context) -> Cleanup_Value {
    id:=cleanup_id(r.b.index)
    cleanup_record_members(r,id,CLEANUP_CONTEXT_TYPE)
    cleanup_link(r.b.index,fields.ambient,cleanup_field_node(r,id,CLEANUP_CONTEXT_TYPE,"allocator",true,true))
    cleanup_link(r.b.index,fields.temp,cleanup_field_node(r,id,CLEANUP_CONTEXT_TYPE,"temp_allocator",true,true))
    return {id=id,members=CLEANUP_CONTEXT_TYPE}
}

cleanup_context_fields :: proc(r:^Cleanup_Reader,v:Cleanup_Value) -> Cleanup_Context {
    if v.id==0 { return {cleanup_id(r.b.index),cleanup_id(r.b.index)} }
    return {
        cleanup_field_node(r,v.id,CLEANUP_CONTEXT_TYPE,"allocator",false),
        cleanup_field_node(r,v.id,CLEANUP_CONTEXT_TYPE,"temp_allocator",false),
    }
}

cleanup_optional_context :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,typ:string) -> bool {
    t:=strings.trim_space(typ)
    if !strings.has_prefix(t,"Maybe(") || !strings.has_suffix(t,")") { return false }
    inner:=strings.trim_space(t[len("Maybe("):len(t)-1])
    return cleanup_type_key(b,scope,inner)==CLEANUP_CONTEXT_TYPE
}

cleanup_native_temp :: proc(idx:^Cleanup_Index,id:int) -> bool {
    _,worker:=idx.thread_temps[id]
    return worker || id==idx.temp_allocator
}

Cleanup_Thread_Context :: struct { input,output,backing,receiver,ambient:int }

// Unindexed callers can enter a procedure with the default context. Include
// recursive chains with no other incoming context, while keeping any known
// override or worker backing on the chain that actually receives it.
cleanup_external_temps :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    // Both passes emit graph arcs. Map iteration changes their order even
    // between two clean builds with identical inputs.
    ordered:=make([dynamic]int,0,2*len(b.procs),b.scratch)
    for _,entry in b.catalog.entries {
        if info,ok:=b.procs[entry]; ok {
            append(&ordered,info.temp,info.thread_temp)
        }
    }
    if memory_partition_temps(idx,ordered[:]) { return }
    params:=make(map[int]bool,b.scratch)
    for id in ordered { params[id]=true }
    reached:=make(map[int]bool,b.scratch)
    queue:=make([dynamic]int,b.scratch)
    // A seed only writes the root's outgoing row and its own previously
    // empty incoming row. Distinct parameters can be collected in order
    // before the closure sees them, even when other inputs have callers.
    seeds:[dynamic]int
    when MEMORY_CONNECTED { seeds.allocator=b.scratch }
    for id in ordered {
        incoming:=cleanup_edges(idx.backward,id)
        if len(incoming.arcs)==0 {
            when MEMORY_CONNECTED {
                if idx.row_build!=nil { append(&seeds,id) } else { cleanup_link(idx,idx.temp_allocator,id) }
            } else { cleanup_link(idx,idx.temp_allocator,id) }
            append(&queue,id); reached[id]=true
        } else {
            for arc in incoming.arcs {
                edge:=cleanup_bound(incoming,arc)
                if !params[edge.to] { append(&queue,id); reached[id]=true; break }
            }
        }
    }
    when MEMORY_CONNECTED {
        if len(seeds)>0 { memory_connected_seeds(idx,seeds[:]) }
    }
    for head:=0;head<len(queue);head+=1 {
        outgoing:=cleanup_edges(idx.forward,queue[head])
        for arc in outgoing.arcs {
            edge:=cleanup_bound(outgoing,arc)
            if params[edge.to] && !reached[edge.to] { reached[edge.to]=true; append(&queue,edge.to) }
        }
    }
    for id in ordered { if !reached[id] { cleanup_link(idx,idx.temp_allocator,id) } }
}

// core:thread._select_context_for_thread retains a supplied allocator, but
// rebinds default_temp_allocator_proc to the new thread's TLS. Keep the
// original call tags when a shared launcher can receive either kind.
cleanup_thread_contexts :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    cleanup_external_temps(b)
    if len(b.thread_contexts)==0 { return }

    // A forwarded Maybe(Context) can be empty at one caller and populated
    // at another. Only the empty variant selects the worker defaults.
    receivers:=make([dynamic]int,b.scratch)
    for spawn in b.thread_contexts { append(&receivers,spawn.receiver) }
    search:=Cleanup_Search{index=idx}
    absent:=cleanup_flow(&search,idx.forward,[]int{cleanup_fact(b.absent_context,1)},
                         {relevant=memory_graph_slice(idx.backward,receivers[:],idx.next)})
    idx.points_limited=idx.points_limited || search.limited
    for spawn in b.thread_contexts {
        if cleanup_reached_at(absent,spawn.receiver,1) || search.limited {
            cleanup_link(idx,idx.heap_allocator,spawn.ambient)
            cleanup_link(idx,idx.temp_allocator,spawn.input)
        }
    }

    // First locate values that could carry the default procedure. The
    // worker-selection operation preserves that property across nested spawns.
    inputs:=make(map[int]int,b.scratch)
    outputs:=make(map[int][dynamic]int,b.scratch)
    for spawn in b.thread_contexts {
        inputs[spawn.output]=spawn.input
        list:=outputs[spawn.input]; list.allocator=b.scratch
        append(&list,spawn.output); outputs[spawn.input]=list
    }
    queue:=make([dynamic]int,b.scratch)
    append(&queue,idx.temp_allocator)
    for id in idx.thread_temps { append(&queue,id) }
    for id in b.default_temp_procs { append(&queue,id) }
    possible:=make(map[int]bool,b.scratch)
    for head:=0;head<len(queue);head+=1 {
        id:=queue[head]
        if possible[id] { continue }
        possible[id]=true
        links:=cleanup_edges(idx.forward,id)
        for arc in links.arcs { edge:=cleanup_bound(links,arc); append(&queue,edge.to) }
        more:=outputs[id]; append(&queue,..more[:])
    }

    for spawn in b.thread_contexts {
        copies:=make(map[int]int,b.scratch)
        clear(&queue)
        // Substitute just the source of the default procedure. Custom-only
        // values keep their original identities and matched call paths.
        project :: proc(b:^Cleanup_Builder,id,backing:int,possible:map[int]bool,copies:^map[int]int,queue:^[dynamic]int) -> int {
            if !possible[id] { return id }
            if cleanup_native_temp(b.index,id) || b.default_temp_procs[id] { return backing }
            if copy,ok:=copies^[id]; ok { return copy }
            copy:=cleanup_id(b.index); copies^[id]=copy; append(queue,id)
            if b.index.shared[id] { b.index.shared[copy]=true }
            return copy
        }
        selected:=project(b,spawn.input,spawn.backing,possible,&copies,&queue)
        for head:=0;head<len(queue);head+=1 {
            id:=queue[head]; into:=copies[id]
            if input,nested:=inputs[id]; nested {
                cleanup_link(idx,project(b,input,spawn.backing,possible,&copies,&queue),into)
                continue
            }
            links:=cleanup_edges(idx.backward,id)
            for arc in links.arcs {
                edge:=cleanup_bound(links,arc)
                from:=project(b,edge.to,spawn.backing,possible,&copies,&queue)
                cleanup_link(idx,from,into,-edge.call,edge.path,edge.kind)
            }
        }
        cleanup_link(idx,selected,spawn.output)
    }
}
