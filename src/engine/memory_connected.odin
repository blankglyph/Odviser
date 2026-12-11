package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"

// The resident checkpoint owns only builder state and boundaries. The matching
// image supplies the payload. A suffix producer may append to either end of
// a relationship, so the two directories have independent cut points.
Memory_Row_Cut :: struct { id,count:int }
Memory_Connected :: struct {
    refs,first_owner,bytes:int,
    arena:mem.Dynamic_Arena,
    record:Memory_Procedure_Group,
    cuts:[2][dynamic]Memory_Row_Cut,
    root,target:string,
    defines:[]string,
    configuration:u64,
}

memory_connected_drop :: proc(x:^Memory_Connected) {
    if x!=nil && sync.atomic_sub(&x.refs,1)==1 {
        mem.dynamic_arena_destroy(&x.arena)
        free(x,runtime.heap_allocator())
    }
}

memory_connected_begin :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture)->bool {
    r:=b.index.row_build
    if r==nil || len(b.procs)<2 { return false }
    g.first_owner=len(r.out.producers)
    c:=b.catalog
    if r.old!=nil && r.old.connected!=nil {
        x:=r.old.connected
        if x.first_owner==g.first_owner && x.root==c.root && x.target==c.build_target &&
           slice.equal(x.defines,c.build_defines) && x.configuration==b.index.increment.current.configuration {
            b.index.increment.prior_group=x.record
        } else { bench_add(.connected_changed,1) }
        return true
    }
    // Preserve independent attachment on scalar corpora. This is a choice
    // of capture policy only. It cannot authorize a replay.
    left:=len(b.procs)/2
    for &e,i in c.entries {
        if i not_in b.procs { continue }
        if e.body==nil || !memory_leaf_shape(&e) { return true }
        left-=1
        if left==0 { break }
    }
    return false
}

memory_connected_save :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture,record:^Memory_Procedure_Group) {
    idx:=b.index
    heap:=runtime.heap_allocator()
    x:=new(Memory_Connected,heap)
    x.refs=1
    mem.dynamic_arena_init(&x.arena,heap,heap)
    context.allocator=mem.dynamic_arena_allocator(&x.arena)
    x.first_owner=g.first_owner
    x.configuration=idx.increment.current.configuration
    x.root=strings.clone(b.catalog.root)
    x.target=strings.clone(b.catalog.build_target)
    x.defines=make([]string,len(b.catalog.build_defines))
    for s,i in b.catalog.build_defines { x.defines[i]=strings.clone(s) }
    x.record.inputs=slice.clone(record.inputs)
    x.record.output=slice.clone(record.output)
    x.record.checksum=record.checksum
    x.record.reads=make(map[int]string)
    x.bytes=len(record.inputs)+len(record.output)
    for id,text in record.reads {
        x.record.reads[id]=strings.clone(text)
        x.bytes+=len(text)
    }
    for graph,d in ([2]Cleanup_Graph{idx.forward,idx.backward}) {
        for page,i in graph.pages {
            if cleanup_stopping(idx) { memory_connected_drop(x); return }
            if page==nil { continue }
            for row,j in page {
                if row.count!=0 { append(&x.cuts[d],Memory_Row_Cut{i*len(page)+j,row.count}) }
            }
        }
        x.bytes+=cap(x.cuts[d])*size_of(Memory_Row_Cut)
    }
    idx.row_build.out.connected=x
    bench_add(.connected_bytes,x.bytes)
}

// Only after the full namespace, prelude, body sources and out-of-group
// reads match. Check the complete directory before publishing any prefix.
memory_connected_valid :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture,out:^Memory_Group_Output)->bool {
    idx:=b.index
    old:=idx.row_build.old
    if old==nil || old.connected==nil || len(out.links)!=0 || g.first_owner+len(out.spans)>len(old.producers) { return false }
    last:=idx.next
    for span,i in out.spans {
        p:=old.producers[g.first_owner+i]
        if p.key.kind!=.Body || p.start!=last || p.count!=span.last-last { return false }
        last=span.last
    }
    for cuts,d in old.connected.cuts {
        for cut,j in cuts {
            if j%4096==0 && cleanup_stopping(idx) { return false }
            if cut.id>last || len(memory_image_row(old,d,cut.id).arcs)<cut.count { return false }
        }
    }
    return true
}

memory_connected_attach :: proc(idx:^Cleanup_Index) {
    r:=idx.row_build
    x:=r.old.connected
    sync.atomic_add(&x.refs,1)
    r.out.connected=x
    bench_add(.connected_bytes,x.bytes)
    bench_add(.connected_edges,r.out.attached_edges)
    for graph,d in ([2]^Cleanup_Graph{&idx.forward,&idx.backward}) {
        for cut,j in x.cuts[d] {
            if j%4096==0 && cleanup_stopping(idx) { return }
            prior:=memory_image_row(r.old,d,cut.id)
            if cut.count<len(prior.arcs) { bench_add(.connected_shared,1) }
            dest:=cleanup_graph_row(graph,cut.id)
            dest^={prior.arcs[:cut.count],cut.count}
            if s:=cleanup_shift(r.old.bindings[d],cut.id); s!=nil {
                memory_row_set_shift(r,graph,d,cut.id,s^)
            } else if cleanup_shift(graph.bindings,cut.id)!=nil {
                graph.bindings.pages[cut.id/len(Cleanup_Shift_Page)][cut.id%len(Cleanup_Shift_Page)]=nil
            }
        }
        bench_add(.connected_rows,len(x.cuts[d]))
    }
}

memory_connected_compare :: proc(idx:^Cleanup_Index) {
    old:=idx.row_build.old
    for graph,d in ([2]Cleanup_Graph{idx.forward,idx.backward}) {
        n:=0
        for id in 1..=idx.next {
            if id%4096==0 && cleanup_stopping(idx) { return }
            row:=cleanup_edges(graph,id)
            if len(row.arcs)==0 { continue }
            assert(old.connected.cuts[d][n]==Memory_Row_Cut{id,len(row.arcs)})
            n+=1
            prior:=Cleanup_Edges{memory_image_row(old,d,id).arcs,cleanup_shift(old.bindings[d],id)}
            for _,j in row.arcs { assert(cleanup_at(prior,j)==cleanup_at(row,j)) }
        }
        assert(n==len(old.connected.cuts[d]))
    }
}

// The mixed external-context producer is independent of the body checkpoint.
// Each seed has no incoming edge at this point. A previous seed in the same
// ordered position therefore owns the first reverse occurrence. A changed
// suffix (or a cycle handled by the subsequent closure) remains independent.
memory_connected_seeds :: proc(idx:^Cleanup_Index,seeds:[]int) {
    b:=idx.row_build
    root:=idx.temp_allocator
    n:=0
    if len(cleanup_edges(idx.forward,root).arcs)==0 {
        b.out.seed_count=len(seeds)
        if b.old!=nil && b.old.seed_count>0 {
            memory_rows_bind(b,idx.next)
            prior:=memory_previous_row(b,0,root)
            if memory_prior(b,root)==root && cleanup_shift(b.old.bindings[0],root)==nil {
                for id in seeds[:min(len(seeds),b.old.seed_count,len(prior.arcs))] {
                    if n%1024==0 && cleanup_stopping(idx) { return }
                    if memory_prior(b,id)!=id || prior.arcs[n].endpoint!=id ||
                       cleanup_shift(b.old.bindings[1],id)!=nil { break }
                    incoming:=memory_previous_row(b,1,id)
                    if len(incoming.arcs)==0 { break }
                    cleanup_graph_row(&idx.backward,id)^={incoming.arcs[:1],1}
                    n+=1
                }
                if n>0 {
                    cleanup_graph_row(&idx.forward,root)^={prior.arcs[:n],n}
                    b.out.external_shared+=n
                    b.out.links+=n; b.out.shared_links+=n
                    b.out.producers[len(b.out.producers)-1].links+=n
                    bench_add(.connected_seeds,n)
                }
            }
        }
    }
    for id,i in seeds[n:] {
        if i%1024==0 && cleanup_stopping(idx) { return }
        cleanup_link(idx,root,id)
    }
}

// Decoded containers otherwise grow inside the published index arena and
// retain every displaced capacity until retirement. Restore the same flat
// heap ownership contract as cleanup_grow_index after the last rejection.
memory_connected_growable :: proc(idx:^Cleanup_Index) {
    restore :: proc(rows:^[dynamic]$T) {
        rows^=slice.clone_to_dynamic(rows^[:],runtime.heap_allocator())
    }
    restore_map :: proc(table:^map[$K]$V) {
        old:=table^
        table^=make(map[K]V,len(old),runtime.heap_allocator())
        for k,v in old { table^[k]=v }
    }
    restore(&idx.evidence)
    restore(&idx.fields)
    restore(&idx.reads)
    restore(&idx.stores)
    restore(&idx.local_bindings)
    restore(&idx.dereferences)
    restore(&idx.borrow_uses)
    restore(&idx.reference_accesses)
    restore_map(&idx.order_field_inputs)
    restore_map(&idx.order_exit_guards)
    restore_map(&idx.order_guards)
    restore_map(&idx.receiver_edges)
}
