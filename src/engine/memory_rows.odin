package engine

import "base:runtime"
import "core:mem"
import "core:sync"

// An image owns numeric payloads and copied declaration witnesses. Drop a catalog,
// analysis arena and dependency prefix without losing the previous rows.
// One writer builds a new image. Its input stays pinned until that writer
// has joined. Published descriptors and arc payloads are never edited.
Memory_Row_Image :: struct {
    configuration:u64,
    arena:^mem.Dynamic_Arena,
    end:Memory_Local_Bases,
    frozen:bool,
    bindings:[2]^Cleanup_Bindings,
    identity_bytes,translated,translated_arcs,ambiguous,rejected:int,
    producers:[dynamic]Memory_Row_Producer,
    attached,attached_edges,attached_values,attached_rows,comparisons,emitted,synthetic:int,
    external_count,external_shared:int,
    pages:[2][]^Memory_Row_Page,
    values,links,shared_values,shared_links,shared_forward,shared_backward:int,
    live_bytes,obsolete_bytes:int,
}
Memory_Row_Kind :: enum { Builtins, Declaration, Defaults, Initializer, Body, Linker }
Memory_Row_Key :: struct { kind:Memory_Row_Kind, declaration:u64 }
Memory_Row_Producer :: struct {
    key:Memory_Row_Key,
    identity:Memory_Row_Identity,
    base:Memory_Local_Bases,
    ambiguous:bool,
    start,count,links:int,
    partition:^Memory_Partition,
}
Memory_Row_Block :: struct {
    arcs:[]Cleanup_Arc,
    details:[]Cleanup_Arc_Detail,
    refs:int,
}
Memory_Row :: struct { arcs:[]Cleanup_Arc, block:^Memory_Row_Block, bytes:int }
Memory_Row_Page :: [len(Cleanup_Graph_Page)]Memory_Row
Memory_Row_Build :: struct {
    old,out:^Memory_Row_Image,
    producers:map[Memory_Row_Key]int,
    names:map[Memory_Row_Name]int,
    shifts:map[Cleanup_Shift]^Cleanup_Shift,
    // Current dense ID -> previous candidate, zero for an unmatched endpoint.
    prior:[dynamic]int,
    previous:Memory_Row_Producer,
    matches:[dynamic]int, // scratch, current producer -> prior producer + 1
    scratch:mem.Allocator,
}

memory_rows_destroy :: proc(image:^Memory_Row_Image) {
    heap:=runtime.heap_allocator()
    for pages in image.pages {
        for page in pages {
            if page==nil { continue }
            for row in page {
                b:=row.block
                if b!=nil && sync.atomic_sub(&b.refs,1)==1 {
                    delete(b.arcs,heap); delete(b.details,heap); free(b,heap)
                }
            }
            free(page,heap)
        }
        delete(pages,heap)
    }
    for p in image.producers { memory_partition_drop(p.partition) }
    if image.arena!=nil { mem.dynamic_arena_destroy(image.arena); free(image.arena,heap) }
    delete(image.producers)
    image^={}
}

// The ordinal within a producer locates a candidate only. In particular,
// even a matching declaration cannot prove that a call still resolves.
// The actual ordered sequence from the current analysis is authoritative.
memory_rows_bind :: proc(b:^Memory_Row_Build,last:int) {
    if len(b.out.producers)==0 { return }
    p:=&b.out.producers[len(b.out.producers)-1]
    p.count=last-p.start
    if b.old==nil { return }
    if len(b.prior)>last { return }
    start:=bench_now(); defer bench_end(.row_rebind,start)
    for len(b.prior)<=last {
        ordinal:=len(b.prior)-p.start
        id:=0
        if ordinal>0 && ordinal<=b.previous.count { id=b.previous.start+ordinal }
        if id!=0 { b.out.shared_values+=1 }
        append(&b.prior,id)
    }
}
memory_rows_owner :: proc(idx:^Cleanup_Index,kind:Memory_Row_Kind,e:^Catalog_Entry=nil) {
    b:=idx.row_build
    if b==nil { return }
    memory_rows_bind(b,idx.next)
    start:=bench_now(); defer bench_end(.row_identity,start)
    identity:=memory_row_identity(b,e,kind)
    ambiguous:=e!=nil && (e.nested_literal || e.key=="" || b.names[{e.key,e.signature}]>1)
    if ambiguous { b.out.ambiguous+=1 }
    key:=Memory_Row_Key{kind=kind}
    if e!=nil { key.declaration=index_order_append(index_order_append(0,e.key),e.signature) }
    b.previous={}; match:=0
    if n:=b.producers[key]; n>0 {
        candidate:=b.old.producers[n-1]
        if !ambiguous && !candidate.ambiguous && candidate.identity==identity { b.previous=candidate; match=n }
        else { b.out.rejected+=1 }
        b.producers[key]=0
    }
    if b.old!=nil { append(&b.matches,match) }
    append(&b.out.producers,Memory_Row_Producer{key=key,identity=identity,ambiguous=ambiguous,base=memory_local_bases(idx),start=idx.next})
}
memory_rows_begin :: proc(idx:^Cleanup_Index,old,out:^Memory_Row_Image,configuration:u64,scratch:mem.Allocator,c:^Catalog=nil) {
    assert(old!=out && len(out.producers)==0)
    out.configuration=configuration
    out.arena=memory_row_arena()
    out.producers.allocator=runtime.heap_allocator()
    b:=new(Memory_Row_Build,scratch)
    b.out=out; b.scratch=scratch
    identity_begin:=bench_now()
    memory_row_namespace(b,c)
    b.shifts=make(map[Cleanup_Shift]^Cleanup_Shift,scratch)
    if old!=nil && old.configuration==configuration && old.frozen && len(old.producers)>0 {
        b.old=old
        b.producers=make(map[Memory_Row_Key]int,len(old.producers),scratch)
        for p,i in old.producers {
            if p.key in b.producers { b.producers[p.key]= -1 } else { b.producers[p.key]=i+1 }
        }
        b.matches=make([dynamic]int,0,len(old.producers),scratch)
        b.prior.allocator=scratch
        append(&b.prior,0)
    }
    bench_end(.row_identity,identity_begin)
    idx.row_build=b
    idx.forward.allocator=scratch; idx.backward.allocator=scratch
    idx.forward.pages.allocator=context.allocator; idx.backward.pages.allocator=context.allocator
    memory_rows_owner(idx,.Builtins)
    // The default allocator IDs already exist when builder scratch opens.
    out.producers[0].start=0
}

memory_previous_row :: #force_inline proc(b:^Memory_Row_Build,direction,id:int)->Memory_Row {
    if b.old==nil || id<=0 || id>=len(b.prior) { return {} }
    previous:=b.prior[id]
    pages:=b.old.pages[direction]
    page:=previous/len(Memory_Row_Page)
    if previous==0 || page>=len(pages) || pages[page]==nil { return {} }
    return pages[page][previous%len(Memory_Row_Page)]
}

// Expose exactly the supported prefix. Giving a borrowed slice no spare
// length forces both ordinary insertion and batch growth to detach on write.
// A missing suffix is never visible, including during linking.
memory_rows_extend :: proc(b:^Memory_Row_Build,g:^Cleanup_Graph,direction,id:int,edge:Cleanup_Edge)->bool {
    prior:=memory_previous_row(b,direction,id)
    if len(prior.arcs)==0 { return false }
    row:=cleanup_graph_row(g,id)
    n:=row.count
    if n>=len(prior.arcs) || n>0 && raw_data(row.buffer)!=raw_data(prior.arcs) { return false }
    // Do not bind a deleted destination to a new occupant of its dense slot.
    // Producer matching selects candidates only. Each occurrence still has
    // to be supported by the fresh stream in its original order.
    old:=Cleanup_Edges{prior.arcs,cleanup_shift(b.old.bindings[direction],b.prior[id])}
    when MEMORY_BENCH { b.out.comparisons+=1 }
    before:=cleanup_at(old,n)
    if edge.to>=len(b.prior) || b.prior[edge.to]!=before.to { return false }
    if edge.call!=0 {
        if edge.call==min(int) || abs(edge.call)>=len(b.prior) || b.prior[abs(edge.call)]!=abs(before.call) { return false }
    }
    // The common case is an event allocated by the active producer.
    // Its ordinal must agree as well as its wire representation.
    if edge.evidence>0 && !memory_local_matches(b,.Evidence,edge.evidence-1,before.evidence-1) { return false }
    if edge.path>0 && !memory_local_matches(b,.Path,edge.path,before.path) { return false }
    raw:=cleanup_expand(prior.arcs[n])
    if n==0 {
        if raw!=edge {
            delta,ok:=memory_row_delta(raw,edge)
            if !ok { return false }
            memory_row_set_shift(b,g,direction,id,delta)
        }
    } else if shift:=cleanup_shift(g.bindings,id); shift!=nil {
        delta,ok:=memory_row_delta(raw,edge)
        if !ok || delta.value!=shift.value || raw.call!=0 && delta.call!=shift.call ||
           raw.path!=0 && delta.path!=shift.path || raw.evidence!=0 && delta.evidence!=shift.evidence { return false }
    } else if raw!=edge { return false }
    row.buffer=prior.arcs[:n+1]
    row.count=n+1
    return true
}

memory_rows_link :: proc(idx:^Cleanup_Index,from:int,edge:Cleanup_Edge) {
    b:=idx.row_build
    if len(b.prior)<=max(from,edge.to,abs(edge.call)) { memory_rows_bind(b,idx.next) }
    reverse:=edge
    reverse.to=from; reverse.call= -edge.call
    f:=memory_rows_extend(b,&idx.forward,0,from,edge)
    r:=memory_rows_extend(b,&idx.backward,1,edge.to,reverse)
    if f && r { b.out.shared_links+=1; return }
    if !f { memory_row_detach(&idx.forward,from) }
    if !r { memory_row_detach(&idx.backward,edge.to) }
    if !f {
        arc:=cleanup_arc(edge,idx.forward.allocator)
        cleanup_insert_edge(&idx.forward,from,arc)
        if !r { cleanup_insert_edge(&idx.backward,edge.to,cleanup_reverse(arc,from,idx.forward.allocator)) }
    } else {
        cleanup_insert_edge(&idx.backward,edge.to,cleanup_arc(reverse,idx.backward.allocator))
    }
}

memory_row_bytes :: proc(arcs:[]Cleanup_Arc)->int {
    n:=len(arcs)*size_of(Cleanup_Arc)
    for a in arcs { if a.endpoint<0 { n+=size_of(Cleanup_Arc_Detail) } }
    return n
}

// Pack only replacement rows. Every slab owns its details, so one shared
// row cannot retain a chain of old arenas. Compact sparsely live slabs.
memory_rows_freeze :: proc(idx:^Cleanup_Index) {
    start:=bench_now(); defer bench_end(.row_freeze,start)
    b:=idx.row_build
    out:=b.out
    memory_rows_bind(b,idx.next)
    out.values=idx.next
    out.end=memory_local_bases(idx)
    heap:=runtime.heap_allocator()
    usage:=make(map[^Memory_Row_Block]int,b.scratch)
    for g,d in ([2]^Cleanup_Graph{&idx.forward,&idx.backward}) {
        for page,i in g.pages {
            if page==nil { continue }
            if cleanup_stopping(idx) { return }
            for &row,j in page {
                if row.count==0 { continue }
                old:=memory_previous_row(b,d,i*len(Memory_Row_Page)+j)
                if row.count==len(old.arcs) && raw_data(row.buffer)==raw_data(old.arcs) {
                    usage[old.block]+=old.bytes
                }
            }
        }
    }
    for slab,n in usage {
        total:=len(slab.arcs)*size_of(Cleanup_Arc)+len(slab.details)*size_of(Cleanup_Arc_Detail)
        if n<total/2 { usage[slab]=0 }
        else { out.obsolete_bytes+=total-n }
    }
    for g,d in ([2]^Cleanup_Graph{&idx.forward,&idx.backward}) {
        out.pages[d]=make([]^Memory_Row_Page,len(g.pages),heap)
        for page,i in g.pages {
            if page==nil { continue }
            if cleanup_stopping(idx) { return }
            dest:=new(Memory_Row_Page,heap)
            out.pages[d][i]=dest
            count,details:=0,0
            for &row,j in page {
                if row.count==0 { continue }
                old:=memory_previous_row(b,d,i*len(Memory_Row_Page)+j)
                if row.count==len(old.arcs) && raw_data(row.buffer)==raw_data(old.arcs) && usage[old.block]>0 {
                    dest[j]=old
                    if cleanup_shift(g.bindings,i*len(Memory_Row_Page)+j)!=nil {
                        out.translated+=1; out.translated_arcs+=row.count
                    }
                    sync.atomic_add(&old.block.refs,1)
                    if d==0 { out.shared_forward+=1 } else { out.shared_backward+=1 }
                    out.live_bytes+=old.bytes
                    continue
                }
                bench_add(.graph_forward_written if d==0 else .graph_reverse_written,1)
                count+=row.count
                for arc in row.buffer[:row.count] { if arc.endpoint<0 { details+=1 } }
            }
            if count==0 { continue }
            bench_add(.graph_arcs_packed,count)
            slab:=new(Memory_Row_Block,heap)
            slab.arcs=make([]Cleanup_Arc,count,heap)
            slab.details=make([]Cleanup_Arc_Detail,details,heap)
            out.live_bytes+=count*size_of(Cleanup_Arc)+details*size_of(Cleanup_Arc_Detail)
            at,detail:=0,0
            for &row,j in page {
                if row.count==0 || dest[j].block!=nil { continue }
                arcs:=slab.arcs[at:at+row.count]; at+=row.count
                copy(arcs,row.buffer[:row.count])
                for &a in arcs {
                    if a.endpoint>=0 { continue }
                    slab.details[detail]=a.detail^
                    a.detail=&slab.details[detail]; detail+=1
                }
                slab.refs+=1
                row.buffer=arcs
                dest[j]={arcs,slab,memory_row_bytes(arcs)}
            }
        }
    }
    // Publish independent descriptors in place. Directory pages were
    // allocated from the result arena. Each nonempty buffer now points
    // either into a retained immutable slab or its packed replacement.
    idx.forward.allocator=context.allocator; idx.backward.allocator=context.allocator
    when MEMORY_BENCH {
        old_values,old_links,kept,replaced:=0,0,0,0
        if b.old!=nil {
            old_values=b.old.values; old_links=b.old.links
            for id in 1..=idx.next {
                prior:=memory_previous_row(b,0,id).arcs
                arcs:=cleanup_edges(idx.forward,id)
                // Shared payloads are retained by construction. Do not
                // re-walk their contents just to compute a diagnostic.
                if len(prior)==len(arcs.arcs) && raw_data(prior)==raw_data(arcs.arcs) {
                    kept+=len(prior)
                    continue
                }
                previous:=Cleanup_Edges{prior,cleanup_shift(b.old.bindings[0],b.prior[id])}
                for j in 0..<min(len(prior),len(arcs.arcs)) {
                    if cleanup_at(previous,j)==cleanup_at(arcs,j) { kept+=1 }
                    else { replaced+=1 }
                }
            }
        }
        bench_add(.row_values_bound,out.shared_values)
        bench_add(.row_values_new,out.values-out.shared_values)
        bench_add(.row_values_removed,old_values-out.shared_values)
        bench_add(.row_links_new,out.links-kept-replaced)
        bench_add(.row_links_removed,old_links-kept-replaced)
        bench_add(.row_links_replaced,replaced)
    }
    out.frozen=true
    idx.row_build=nil
    out.identity_bytes+=cap(out.producers)*size_of(Memory_Row_Producer)
    bench_add(.external_shared,out.external_shared)
    bench_add(.partition_hits,out.attached)
    bench_add(.partition_edges,out.attached_edges)
    bench_add(.partition_values,out.attached_values)
    bench_add(.partition_rows,out.attached_rows)
    bench_add(.graph_producers,len(out.producers)-out.attached)
    bench_add(.graph_skipped,out.attached)
    bench_add(.graph_emitted,out.emitted)
    bench_add(.graph_compared,out.comparisons)
    bench_add(.graph_synthetic,out.synthetic)
    bench_add(.graph_values,out.values-out.attached_values)
    bench_add(.row_identity_bytes,out.identity_bytes)
    bench_add(.row_translated,out.translated)
    bench_add(.row_translated_arcs,out.translated_arcs)
    bench_add(.row_ambiguous,out.ambiguous)
    bench_add(.row_rejected,out.rejected)
    bench_add(.rows_forward_shared,out.shared_forward)
    bench_add(.rows_backward_shared,out.shared_backward)
    bench_add(.row_bytes,out.live_bytes)
    bench_add(.row_obsolete_bytes,out.obsolete_bytes)
    bench_add(.row_links_avoided,out.shared_links)
}
