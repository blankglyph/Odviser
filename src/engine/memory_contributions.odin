package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"

// A certificate is minted only by the closed leaf reader after a successful
// fresh walk. The on-disk leaf ID and the row hash are never certificates.
// Adjacency payloads stay in the existing slabs. This separate, immutable
// recipe owns its strings and remains valid after the catalog is retired.
MEMORY_CONTRIBUTIONS :: #config(ODVISER_MEMORY_CONTRIBUTIONS,true)
Memory_Partition_Record :: struct {
    refs:int,
    arena:mem.Dynamic_Arena,
    leaf:Memory_Leaf,
    rows:[]Memory_Partition_Row,
}
Memory_Partition_Row :: struct {
    direction,slot,target,count:int,
}
Memory_Partition :: struct {
    record:^Memory_Partition_Record,
    base:Memory_Leaf_Capture,
}

memory_partition_drop :: proc(p:^Memory_Partition) {
    if p==nil || sync.atomic_sub(&p.record.refs,1)!=1 { return }
    mem.dynamic_arena_destroy(&p.record.arena)
    free(p.record,runtime.heap_allocator())
}

memory_partition_bind :: proc(b:^Memory_Row_Build,c:^Memory_Leaf_Capture,record:^Memory_Partition_Record) {
    a:=mem.dynamic_arena_allocator(b.out.arena)
    part:=new(Memory_Partition,a)
    part.record=record
    part.base={start=c.start,proof=c.proof,result=c.result,ambient=c.ambient,temp=c.temp,params=slice.clone(c.params,a)}
    sync.atomic_add(&record.refs,1)
    b.out.producers[len(b.out.producers)-1].partition=part
}

memory_partition_capture :: proc(idx:^Cleanup_Index,c:^Memory_Leaf_Capture,x:^Memory_Leaf,scratch:mem.Allocator) {
    when !MEMORY_CONTRIBUTIONS { return }
    b:=idx.row_build
    if b==nil || len(x.links)==0 || idx.increment.group_capture!=nil { return }
    owner:=&b.out.producers[len(b.out.producers)-1]
    if owner.ambiguous || owner.key.kind!=.Body || owner.links!=len(x.links) { return }
    begin:=bench_now(); defer bench_end(.partition_capture,begin)
    // Every contributing occurrence must be the entire row at this point.
    // Mixed targets need distinct translations and stay on ordinary replay.
    rows:=make([dynamic]Memory_Partition_Row,scratch)
    at:=make(map[[2]int]int,scratch)
    for link,i in x.links {
        if i%256==0 && cleanup_stopping(idx) { return }
        for d in 0..<2 {
            slot,target:=link[d],link[1-d]
            if slot<=0 || slot==LEAF_TEMP || slot==LEAF_AMBIENT { return }
            key:=[2]int{d,slot}
            if n:=at[key]; n>0 {
                row:=&rows[n-1]
                if row.target!=target && max(row.target,target)>x.values { return }
                row.count+=1
            } else {
                append(&rows,Memory_Partition_Row{d,slot,target,1})
                at[key]=len(rows)
            }
        }
    }
    for row in rows {
        g:=idx.forward if row.direction==0 else idx.backward
        if len(cleanup_edges(g,leaf_value(c,row.slot)).arcs)!=row.count { return }
    }
    heap:=runtime.heap_allocator()
    record:=new(Memory_Partition_Record,heap)
    payload:=memory_leaf_size(x)+len(rows)*size_of(Memory_Partition_Row)
    mem.dynamic_arena_init(&record.arena,heap,heap,block_size=payload+512)
    context.allocator=mem.dynamic_arena_allocator(&record.arena)
    record.rows=slice.clone(rows[:])
    record.leaf=memory_leaf_copy(x^)
    own :: proc(site:^Cleanup_Site) {
        site.text=strings.clone(site.text)
        site.label=site.text if site.label==site.text else strings.clone(site.label)
    }
    leaf:=&record.leaf
    for &a in leaf.evidence { own(&a.site) }
    for &a in leaf.allocations { own(&a.site) }
    for &a in leaf.releases { own(&a.site) }
    for &a in leaf.returns { own(&a.site) }
    for &a in leaf.aliases { own(&a.site) }
    for &a in leaf.uses { own(&a.site) }
    for &s in leaf.explicit { s=strings.clone(s) }
    memory_partition_bind(b,c,record)
    bench_add(.partition_created,1)
    bench_add(.partition_bytes,payload+size_of(Memory_Partition_Record)-size_of(Memory_Leaf))
}

// Called after current declaration, namespace and negative builtin checks.
// A matched producer has exact implementation and signature witnesses.
// Preflight both directions before exposing any row. A prior suffix (even
// one from the linker) or a current prefix forces ordinary ordered replay.
memory_partition_attach :: proc(idx:^Cleanup_Index,c:^Memory_Leaf_Capture,identity:u64)->^Memory_Leaf {
    when !MEMORY_CONTRIBUTIONS || VERIFY_LEAVES { return nil }
    b:=idx.row_build
    if b==nil || b.previous.partition==nil || idx.increment.group_capture!=nil { return nil }
    part:=b.previous.partition
    record:=part.record
    x:=&record.leaf
    if x.identity!=identity || len(c.params)!=len(part.base.params) || x.values>=max(int)-c.start ||
       len(x.evidence)>max(int)-c.proof || len(x.aliases)>max(int)-c.borrow ||
       b.out.producers[len(b.out.producers)-1].links!=0 { return nil }
    begin:=bench_now(); defer bench_end(.partition_attach,begin)
    // Only locals and distinct procedure formals/results are admitted.
    // Compare the previous generation's actual slot with the range map.
    for row,i in record.rows {
        if i%256==0 && cleanup_stopping(idx) { return nil }
        id:=leaf_value(c,row.slot)
        prior:=leaf_value(&part.base,row.slot)
        if id<=0 || prior<=0 { return nil }
        if row.slot>x.values && (id>=len(b.prior) || b.prior[id]!=prior) { return nil }
        g:=idx.forward if row.direction==0 else idx.backward
        if len(cleanup_edges(g,id).arcs)!=0 { return nil }
        pages:=b.old.pages[row.direction]
        page:=prior/len(Memory_Row_Page)
        if page>=len(pages) || pages[page]==nil || len(pages[page][prior%len(Memory_Row_Page)].arcs)!=row.count { return nil }
    }
    // No cancellation return halfway through installation. The bounded
    // leaf finishes atomically with respect to the private builder.
    for row in record.rows {
        d:=row.direction
        g:=&idx.forward if d==0 else &idx.backward
        id,prior:=leaf_value(c,row.slot),leaf_value(&part.base,row.slot)
        old:=b.old.pages[d][prior/len(Memory_Row_Page)][prior%len(Memory_Row_Page)]
        shift:=Cleanup_Shift{}
        if prev:=cleanup_shift(b.old.bindings[d],prior); prev!=nil { shift=prev^ }
        shift.value+=leaf_value(c,row.target)-leaf_value(&part.base,row.target)
        shift.evidence+=c.proof-part.base.proof
        if shift!={} { memory_row_set_shift(b,g,d,id,shift) }
        dest:=cleanup_graph_row(g,id)
        dest^={old.arcs,row.count}
    }
    memory_partition_bind(b,c,record)
    out:=b.out
    out.attached+=1; out.attached_edges+=len(x.links); out.attached_values+=x.values
    out.attached_rows+=len(record.rows)
    out.links+=len(x.links); out.shared_links+=len(x.links)
    out.producers[len(out.producers)-1].links=len(x.links)
    return x
}

// A synthetic star is a complete partition when every procedure temp
// input is externally seeded. Its negative dependency is the absence of
// ANY incoming edge before this linker step. One caller invalidates it.
// The declaration pass reserves temp then thread_temp in catalog order.
// Equal cardinality and an increasing, exact declaration mapping prove
// that no old member disappeared or changed role.
memory_partition_temps :: proc(idx:^Cleanup_Index,ordered:[]int)->bool {
    when !MEMORY_CONTRIBUTIONS { return false }
    b:=idx.row_build
    if b==nil || len(ordered)==0 { return false }
    root:=idx.temp_allocator
    if len(cleanup_edges(idx.forward,root).arcs)!=0 { return false }
    memory_rows_bind(b,idx.next)
    reuse:=b.old!=nil && b.old.external_count==len(ordered) && b.prior[root]==root &&
        len(memory_previous_row(b,0,root).arcs)==len(ordered)
    last:=0
    for id,i in ordered {
        if i%1024==0 && cleanup_stopping(idx) { return true }
        if id<=last || len(cleanup_edges(idx.backward,id).arcs)!=0 { return false }
        last=id
        if reuse && (b.prior[id]!=id || len(memory_previous_row(b,1,id).arcs)!=1) { reuse=false }
    }
    out:=b.out
    out.external_count=len(ordered)
    if !reuse {
        // All inputs are reached immediately. The closure cannot add any.
        for id,i in ordered {
            if i%1024==0 && cleanup_stopping(idx) { return true }
            cleanup_link(idx,root,id)
        }
        return true
    }
    for id,i in ordered {
        if i%1024==0 && cleanup_stopping(idx) { return true }
        incoming:=memory_previous_row(b,1,id)
        cleanup_graph_row(&idx.backward,id)^={incoming.arcs,1}
        if s:=cleanup_shift(b.old.bindings[1],id); s!=nil { memory_row_set_shift(b,&idx.backward,1,id,s^) }
    }
    outgoing:=memory_previous_row(b,0,root)
    cleanup_graph_row(&idx.forward,root)^={outgoing.arcs,len(ordered)}
    if s:=cleanup_shift(b.old.bindings[0],root); s!=nil { memory_row_set_shift(b,&idx.forward,0,root,s^) }
    out.external_shared=len(ordered)
    out.links+=len(ordered); out.shared_links+=len(ordered)
    out.producers[len(out.producers)-1].links+=len(ordered)
    return true
}
