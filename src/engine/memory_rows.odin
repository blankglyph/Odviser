package engine

import "base:runtime"
import "core:mem"
import "core:sync"

// An image owns only numeric graph data. The editor can drop a catalog,
// analysis arena and dependency prefix without losing the previous rows.
// One writer builds a new image. Its input stays pinned until that writer
// has joined. Published descriptors and arc payloads are never edited.
Memory_Row_Image :: struct {
    configuration:u64,
    producers:[dynamic]Memory_Row_Producer,
    sources:[dynamic]int, // producer ranges index this stream, nth occurrence selects nth outgoing arc
    pages:[2][]^Memory_Row_Page,
    values,links,shared_values,shared_links,shared_forward,shared_backward:int,
    live_bytes,obsolete_bytes:int,
}
Memory_Row_Kind :: enum { Builtins, Declaration, Defaults, Initializer, Body, Linker }
Memory_Row_Key :: struct { kind:Memory_Row_Kind, declaration:u64 }
Memory_Row_Producer :: struct {
    key:Memory_Row_Key,
    start,count,first_link,links:int,
}
Memory_Row_Block :: struct {
    arcs:[]Cleanup_Arc,
    details:[]Cleanup_Arc_Detail,
    refs:int,
}
Memory_Row :: struct { arcs:[]Cleanup_Arc, block:^Memory_Row_Block }
Memory_Row_Page :: [len(Cleanup_Graph_Page)]Memory_Row
Memory_Row_Build :: struct {
    old,out:^Memory_Row_Image,
    producers:map[Memory_Row_Key]int,
    // Current dense ID -> previous candidate, zero for an unmatched endpoint.
    prior:[dynamic]int,
    previous:Memory_Row_Producer,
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
    delete(image.sources)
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
    key:=Memory_Row_Key{kind=kind}
    if e!=nil { key.declaration=index_order_append(index_order_append(0,e.key),e.signature) }
    b.previous={}
    if n:=b.producers[key]; n>0 {
        b.previous=b.old.producers[n-1]
        b.producers[key]=0
    }
    append(&b.out.producers,Memory_Row_Producer{key=key,start=idx.next,first_link=b.out.links})
}
memory_rows_begin :: proc(idx:^Cleanup_Index,old,out:^Memory_Row_Image,configuration:u64,scratch:mem.Allocator) {
    assert(old!=out && len(out.producers)==0)
    out.configuration=configuration
    out.producers.allocator=runtime.heap_allocator()
    out.sources.allocator=runtime.heap_allocator()
    b:=new(Memory_Row_Build,scratch)
    b.out=out; b.scratch=scratch
    if old!=nil && old.configuration==configuration && len(old.producers)>0 {
        b.old=old
        b.producers=make(map[Memory_Row_Key]int,len(old.producers),scratch)
        for p,i in old.producers {
            if p.key in b.producers { b.producers[p.key]= -1 } else { b.producers[p.key]=i+1 }
        }
        b.prior.allocator=scratch
        append(&b.prior,0)
    }
    idx.row_build=b
    idx.forward.allocator=scratch; idx.backward.allocator=scratch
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
    if n>=len(prior.arcs) || n>0 && raw_data(row.buffer)!=raw_data(prior.arcs) ||
       cleanup_expand(prior.arcs[n])!=edge { return false }
    row.buffer=prior.arcs[:n+1]
    row.count=n+1
    return true
}

memory_rows_link :: proc(idx:^Cleanup_Index,from:int,edge:Cleanup_Edge) {
    b:=idx.row_build
    if len(b.prior)<=max(from,edge.to) { memory_rows_bind(b,idx.next) }
    reverse:=edge
    reverse.to=from; reverse.call= -edge.call
    f:=memory_rows_extend(b,&idx.forward,0,from,edge)
    r:=memory_rows_extend(b,&idx.backward,1,edge.to,reverse)
    if f && r { b.out.shared_links+=1; return }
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
                    usage[old.block]+=memory_row_bytes(old.arcs)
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
                    sync.atomic_add(&old.block.refs,1)
                    if d==0 { out.shared_forward+=1 } else { out.shared_backward+=1 }
                    out.live_bytes+=memory_row_bytes(old.arcs)
                    continue
                }
                count+=row.count
                for arc in row.buffer[:row.count] { if arc.endpoint<0 { details+=1 } }
            }
            if count==0 { continue }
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
                dest[j]={arcs,slab}
            }
        }
    }
    // Publish independent row descriptors. No directory or detail pointer
    // from the builder arena may escape, even for empty rows.
    for g,d in ([2]^Cleanup_Graph{&idx.forward,&idx.backward}) {
        g.allocator=context.allocator
        g.pages=make([dynamic]^Cleanup_Graph_Page,len(out.pages[d]))
        for page,i in out.pages[d] {
            if page==nil { continue }
            dir:=new(Cleanup_Graph_Page)
            g.pages[i]=dir
            for &row,j in page { dir[j]={row.arcs,len(row.arcs)} }
        }
    }
    when MEMORY_BENCH {
        old_values,old_links,kept,replaced:=0,0,0,0
        if b.old!=nil {
            old_values=b.old.values; old_links=b.old.links
            for id in 1..=idx.next {
                prior:=memory_previous_row(b,0,id).arcs
                arcs:=cleanup_edges(idx.forward,id)
                for j in 0..<min(len(prior),len(arcs)) {
                    if cleanup_expand(prior[j])==cleanup_expand(arcs[j]) { kept+=1 }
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
    idx.row_build=nil
    bench_add(.rows_forward_shared,out.shared_forward)
    bench_add(.rows_backward_shared,out.shared_backward)
    bench_add(.row_bytes,out.live_bytes)
    bench_add(.row_obsolete_bytes,out.obsolete_bytes)
    bench_add(.row_links_avoided,out.shared_links)
}
