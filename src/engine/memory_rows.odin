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
    connected:^Memory_Connected,
    arena:^mem.Dynamic_Arena,
    backing:^Bench_Backing,
    end:Memory_Local_Bases,
    frozen:bool,
    bindings:[2]^Cleanup_Bindings,
    identity_bytes,translated,translated_arcs,ambiguous,rejected:int,
    producers:[dynamic]Memory_Row_Producer,
    attached,attached_edges,attached_values,attached_rows,comparisons,emitted,synthetic:int,
    external_count,external_shared,plain:int,
    seed_count:int,
    pages:[2][]^Memory_Row_Page,
    blocks:[dynamic]^Memory_Row_Block,
    pending:[2]Memory_Row_Pool,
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
// A page borrows the image's reader directory. Each nonempty slot names
// one of at most 1024 slabs. A saturated detail count is an escape, never
// a truncated byte count. Counts and graph endpoints remain native ints.
Memory_Row_Page :: struct {
    rows:^Cleanup_Graph_Page,
    owners:[dynamic]^Memory_Row_Block,
    wide:[]int,
    slots:[len(Cleanup_Graph_Page)]struct { owner,details:u16 },
}
#assert(len(Cleanup_Graph_Page)<=max(u16))
Memory_Row_Usage :: struct { live:int, page:^Memory_Row_Page, owner:u16 }

memory_image_row :: #force_inline proc(image:^Memory_Row_Image,direction,id:int)->Memory_Row {
    pages:=image.pages[direction]
    i,j:=id/len(Cleanup_Graph_Page),id%len(Cleanup_Graph_Page)
    if id<=0 || i>=len(pages) || pages[i]==nil { return {} }
    page:=pages[i]
    slot:=page.slots[j]
    if slot.owner==0 { return {} }
    arcs:=page.rows[j].buffer
    details:=int(slot.details)
    if slot.details==max(u16) { details=page.wide[j] }
    bytes:=len(arcs)*size_of(Cleanup_Arc)+details*size_of(Cleanup_Arc_Detail)
    return {arcs,page.owners[slot.owner-1],bytes}
}
Memory_Row_Build :: struct {
    old,out:^Memory_Row_Image,
    producers:map[Memory_Row_Key]int,
    names:map[Memory_Row_Name]int,
    shifts:map[Cleanup_Shift]^Cleanup_Shift,
    // Current dense ID -> previous candidate, zero for an unmatched endpoint.
    prior:[dynamic]^Memory_Prior_Page,
    wide:[dynamic]^Memory_Wide_Page,
    bound:int,
    previous:Memory_Row_Producer,
    matches:[dynamic]int, // scratch, current producer -> prior producer + 1
    scratch:mem.Allocator,
}

// Grow only the directory. The previous image determines whether every
// possible mapping fits, independently of the new image's size.
Memory_Prior_Page :: [4096]u32
Memory_Wide_Page :: [len(Memory_Prior_Page)]int
memory_prior_append :: #force_inline proc(b:^Memory_Row_Build,id:int) {
    i,j:=b.bound/len(Memory_Prior_Page),b.bound%len(Memory_Prior_Page)
    if u64(b.old.values)<=u64(max(u32)) {
        if j==0 { append(&b.prior,new(Memory_Prior_Page,b.scratch)) }
        assert(id>=0 && id<=b.old.values)
        b.prior[i][j]=u32(id)
    } else {
        if j==0 { append(&b.wide,new(Memory_Wide_Page,b.scratch)) }
        b.wide[i][j]=id
    }
    b.bound+=1
}

memory_prior :: #force_inline proc(b:^Memory_Row_Build,id:int)->int {
    i,j:=id/len(Memory_Prior_Page),id%len(Memory_Prior_Page)
    if len(b.wide)>0 { return b.wide[i][j] }
    return int(b.prior[i][j])
}

memory_rows_destroy :: proc(image:^Memory_Row_Image) {
    heap:=runtime.heap_allocator()
    memory_rows_discard_pending(image)
    when MEMORY_CONNECTED { memory_connected_drop(image.connected) }
    for b in image.blocks {
        if sync.atomic_sub(&b.refs,1)==1 {
            delete(b.arcs,heap); delete(b.details,heap); free(b,heap)
        }
    }
    for p in image.producers { memory_partition_drop(p.partition) }
    if image.arena!=nil { mem.dynamic_arena_destroy(image.arena); free(image.arena,heap) }
    when MEMORY_BENCH {
        if image.backing!=nil { bench_release(image.backing); free(image.backing,heap) }
    }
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
    if b.bound>last { return }
    start:=bench_now(); defer bench_end(.row_rebind,start)
    for b.bound<=last {
        ordinal:=b.bound-p.start
        id:=0
        if ordinal>0 && ordinal<=b.previous.count { id=b.previous.start+ordinal }
        if id!=0 { b.out.shared_values+=1 }
        memory_prior_append(b,id)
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
    when MEMORY_BENCH { out.backing=new(Bench_Backing,runtime.heap_allocator()) }
    out.arena=memory_row_arena(out.backing,c)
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
        b.wide.allocator=scratch
        memory_prior_append(b,0)
    }
    bench_end(.row_identity,identity_begin)
    idx.row_build=b
    idx.forward.allocator=scratch; idx.backward.allocator=scratch
    a:=mem.dynamic_arena_allocator(out.arena)
    idx.forward.pages.allocator=a; idx.backward.pages.allocator=a
    out.blocks.allocator=a
    for &pool in out.pending { pool.pages.allocator=runtime.heap_allocator() }
    memory_rows_owner(idx,.Builtins)
    // The default allocator IDs already exist when builder scratch opens.
    out.producers[0].start=0
}

memory_previous_row :: #force_inline proc(b:^Memory_Row_Build,direction,id:int)->Memory_Row {
    if b.old==nil || id<=0 || id>=b.bound { return {} }
    return memory_image_row(b.old,direction,memory_prior(b,id))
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
    old:=Cleanup_Edges{prior.arcs,cleanup_shift(b.old.bindings[direction],memory_prior(b,id))}
    when MEMORY_BENCH { b.out.comparisons+=1 }
    when MEMORY_CONNECTED {
        // The current producer just supplied the complete occurrence. For
        // plain, unshifted flow the two machine words are its entire payload.
        arc:=prior.arcs[n]
        if arc.endpoint==edge.to && arc.call==0 && edge.call==0 && edge.kind==.Flow &&
           edge.path==0 && edge.evidence==0 && old.shift==nil && cleanup_shift(g.bindings,id)==nil &&
           edge.to<b.bound && memory_prior(b,edge.to)==edge.to {
            row^={prior.arcs[:n+1],n+1}
            when MEMORY_BENCH { b.out.plain+=1 }
            return true
        }
    }
    before:=cleanup_at(old,n)
    if edge.to>=b.bound || memory_prior(b,edge.to)!=before.to { return false }
    if edge.call!=0 {
        if edge.call==min(int) || abs(edge.call)>=b.bound || memory_prior(b,abs(edge.call))!=abs(before.call) { return false }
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
    if b.bound<=max(from,edge.to,abs(edge.call)) { memory_rows_bind(b,idx.next) }
    reverse:=edge
    reverse.to=from; reverse.call= -edge.call
    f:=memory_rows_extend(b,&idx.forward,0,from,edge)
    r:=memory_rows_extend(b,&idx.backward,1,edge.to,reverse)
    if f && r { b.out.shared_links+=1; return }
    if !f { memory_row_detach(&idx.forward,from,b,0) }
    if !r { memory_row_detach(&idx.backward,edge.to,b,1) }
    if !f {
        arc:=cleanup_arc(edge,idx.forward.allocator)
        cleanup_insert_edge(&idx.forward,from,arc,b,0)
        if !r { cleanup_insert_edge(&idx.backward,edge.to,cleanup_reverse(arc,from,idx.forward.allocator),b,1) }
    } else {
        cleanup_insert_edge(&idx.backward,edge.to,cleanup_arc(reverse,idx.backward.allocator),b,1)
    }
}

memory_row_slot :: proc(page:^Memory_Row_Page,j:int,owner:u16,details:int) {
    if details>=int(max(u16)) {
        if page.wide==nil { page.wide=make([]int,len(page.slots),page.owners.allocator) }
        page.wide[j]=details
        page.slots[j]={owner,max(u16)}
        return
    }
    page.slots[j]={owner,u16(details)}
}

// A removed suffix leaves a supported prefix. Keep the visible length
// exact and charge only live details to the slab admission decision.
memory_row_prefix :: proc(b:^Memory_Row_Build,d,id:int,buffer:[]Cleanup_Arc,count:int)->Memory_Row {
    old:=memory_previous_row(b,d,id)
    when MEMORY_CONNECTED {
        if count<len(old.arcs) && raw_data(old.arcs)==raw_data(buffer) {
            removed:=len(old.arcs)-count
            if removed<count {
                old.bytes-=removed*size_of(Cleanup_Arc)
                for arc in old.arcs[count:] { if arc.endpoint<0 { old.bytes-=size_of(Cleanup_Arc_Detail) } }
            } else {
                old.bytes=count*size_of(Cleanup_Arc)
                for arc in old.arcs[:count] { if arc.endpoint<0 { old.bytes+=size_of(Cleanup_Arc_Detail) } }
            }
            old.arcs=old.arcs[:count]
        }
    }
    return old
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
    a:=mem.dynamic_arena_allocator(out.arena)
    defer {
        // A canceled low-level build must not expose pointers to released
        // scratch chunks or borrowed prefixes, even before its caller joins.
        if !out.frozen { idx.forward={}; idx.backward={} }
        memory_rows_discard_pending(out)
    }
    if cleanup_stopping(idx) { return }
    usage:=make(map[^Memory_Row_Block]Memory_Row_Usage,b.scratch)
    if b.old!=nil {
        for g,d in ([2]^Cleanup_Graph{&idx.forward,&idx.backward}) {
            for page,i in g.pages {
                if page==nil { continue }
                if cleanup_stopping(idx) { return }
                for &row,j in page {
                    if row.count==0 { continue }
                    old:=memory_row_prefix(b,d,i*len(Cleanup_Graph_Page)+j,row.buffer,row.count)
                    if row.count==len(old.arcs) && raw_data(row.buffer)==raw_data(old.arcs) {
                        if u:=&usage[old.block]; u!=nil { u.live+=old.bytes }
                        else { usage[old.block]={live=old.bytes} }
                    }
                }
            }
        }
        // Pin in prior directory order, once per image, including partial
        // builds. Destruction never depends on how many pages were packed.
        for slab in b.old.blocks {
            n:=usage[slab].live
            if n==0 { continue }
            total:=len(slab.arcs)*size_of(Cleanup_Arc)+len(slab.details)*size_of(Cleanup_Arc_Detail)
            if n<total/2 { usage[slab]={}; continue }
            sync.atomic_add(&slab.refs,1)
            append(&out.blocks,slab)
            out.obsolete_bytes+=total-n
            bench_add(.row_shared_slab_bytes,total)
        }
        bench_add(.row_pins,len(out.blocks))
        bench_add(.row_previous_bytes,b.old.live_bytes+b.old.obsolete_bytes)
    }
    for g,d in ([2]^Cleanup_Graph{&idx.forward,&idx.backward}) {
        out.pages[d]=make([]^Memory_Row_Page,len(g.pages),a)
        for page,i in g.pages {
            if cleanup_stopping(idx) { return }
            if i%ROW_POOL_PAGES==0 && i!=0 { memory_row_release(&out.pending[d],i/ROW_POOL_PAGES-1) }
            if page==nil { continue }
            dest:=new(Memory_Row_Page,a)
            dest.rows=page
            dest.owners.allocator=a
            out.pages[d][i]=dest
            count,details:=0,0
            for &row,j in page {
                if row.count==0 { continue }
                id:=i*len(Cleanup_Graph_Page)+j
                old:=memory_row_prefix(b,d,id,row.buffer,row.count)
                if row.count==len(old.arcs) && raw_data(row.buffer)==raw_data(old.arcs) && usage[old.block].live>0 {
                    when MEMORY_BENCH && MEMORY_CONNECTED {
                        if row.count<len(memory_previous_row(b,d,id).arcs) { bench_add(.connected_trims,1) }
                    }
                    u:=&usage[old.block]
                    if u.page!=dest {
                        append(&dest.owners,old.block)
                        u.page=dest; u.owner=u16(len(dest.owners))
                    }
                    annotations:=(old.bytes-row.count*size_of(Cleanup_Arc))/size_of(Cleanup_Arc_Detail)
                    memory_row_slot(dest,j,u.owner,annotations)
                    if cleanup_shift(g.bindings,id)!=nil {
                        out.translated+=1; out.translated_arcs+=row.count
                    }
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
            slab.refs=1
            append(&out.blocks,slab)
            append(&dest.owners,slab)
            slab.arcs=make([]Cleanup_Arc,count,heap)
            slab.details=make([]Cleanup_Arc_Detail,details,heap)
            out.live_bytes+=count*size_of(Cleanup_Arc)+details*size_of(Cleanup_Arc_Detail)
            at,detail:=0,0
            for &row,j in page {
                if row.count==0 || dest.slots[j].owner!=0 { continue }
                arcs:=slab.arcs[at:at+row.count]; at+=row.count
                copy(arcs,row.buffer[:row.count])
                first:=detail
                for &arc in arcs {
                    if arc.endpoint>=0 { continue }
                    slab.details[detail]=arc.detail^
                    arc.detail=&slab.details[detail]; detail+=1
                }
                row.buffer=arcs
                memory_row_slot(dest,j,u16(len(dest.owners)),detail-first)
            }
        }
        if len(g.pages)>0 { memory_row_release(&out.pending[d],(len(g.pages)-1)/ROW_POOL_PAGES) }
    }
    // Publish independent descriptors in place. Directory pages were
    // allocated from the image arena. Each nonempty buffer now points
    // either into a retained immutable slab or its packed replacement.
    idx.forward.allocator=context.allocator; idx.backward.allocator=context.allocator
    when MEMORY_BENCH {
        bench_storage.image=bench_region(out.backing)
        bench_add(.row_slab_count,len(out.blocks))
        bench_add(.row_ref_bytes,len(out.blocks)*size_of(int))
        bench_add(.row_prior_bytes,len(b.prior)*size_of(Memory_Prior_Page)+len(b.wide)*size_of(Memory_Wide_Page))
        bench_add(.row_producer_bytes,len(out.producers)*size_of(Memory_Row_Producer))
        bench_add(.row_producer_spare,(cap(out.producers)-len(out.producers))*size_of(Memory_Row_Producer))
        bench_add(.row_evidence_bytes,len(idx.evidence)*size_of(Memory_Evidence_Step))
        for &producer in out.producers {
            if p:=producer.partition; p!=nil {
                r:=p.record
                bench_add(.row_record_bytes,memory_leaf_size(&r.leaf)+len(r.rows)*size_of(Memory_Partition_Row)+size_of(Memory_Partition_Record)-size_of(Memory_Leaf))
                bench_add(.row_record_reserved,size_of(Memory_Partition_Record)+r.arena.block_size*(len(r.arena.used_blocks)+int(r.arena.current_block!=nil)))
            }
        }
        for pages,d in out.pages {
            bytes:=0
            bench_add(.row_directory_bytes,len(pages)*size_of(^Memory_Row_Page))
            for p in pages {
                if p==nil { continue }
                bench_add(.row_owner_bytes,size_of(Memory_Row_Page)+cap(p.owners)*size_of(^Memory_Row_Block)+len(p.wide)*size_of(int))
                for &row,j in p.rows {
                    bytes+=row.count*size_of(Cleanup_Arc)
                    n:=int(p.slots[j].details)
                    if n==int(max(u16)) { n=p.wide[j] }
                    bytes+=n*size_of(Cleanup_Arc_Detail)
                }
            }
            bench_add(.row_forward_bytes if d==0 else .row_reverse_bytes,bytes)
        }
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
                previous:=Cleanup_Edges{prior,cleanup_shift(b.old.bindings[0],memory_prior(b,id))}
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
    if cleanup_stopping(idx) { return }
    out.frozen=true
    idx.row_build=nil
    out.identity_bytes+=cap(out.producers)*size_of(Memory_Row_Producer)
    bench_add(.connected_plain,out.plain)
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
