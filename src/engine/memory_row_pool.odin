package engine

import "base:runtime"
import "core:mem"
import vm "core:mem/virtual"

// A short run of consecutive pages freezes together. Only the mutable
// arc arrays belong here. Details can be referenced in both directions
// and therefore stay in builder scratch until both have been packed.
ROW_POOL_PAGES :: 8
Memory_Row_Pool :: struct { pages:[dynamic]^Memory_Row_Chunk }
Memory_Row_Chunk :: struct {
    next:^Memory_Row_Chunk,
    arcs:[]Cleanup_Arc,
    used:int,
    mapped:bool,
}

memory_row_buffer :: proc(b:^Memory_Row_Build,d,id,n:int,a:mem.Allocator)->[]Cleanup_Arc {
    if b==nil { return make([]Cleanup_Arc,n,a) }
    p:=&b.out.pending[d]
    i:=id/len(Cleanup_Graph_Page)/ROW_POOL_PAGES
    if i>=len(p.pages) { resize(&p.pages,i+1) }
    head:=p.pages[i]
    if head==nil || len(head.arcs)-head.used<n {
        heap:=runtime.heap_allocator()
        // Start small for sparse edits. Keep the unused tail available
        // when a single high-fanout row requires a dedicated allocation.
        chunk:=new(Memory_Row_Chunk,heap)
        capacity:=128
        if head!=nil { capacity=2*min(2048,len(head.arcs)) }
        length:=max(capacity,n)
        // Keep large short-lived buffers out of the heap that hosts the
        // long-lived index and later solver allocations. The ordinary
        // allocator remains a fallback if a mapping is unavailable.
        if length>=1024 && length<=max(int)/size_of(Cleanup_Arc) {
            size:=uint(length*size_of(Cleanup_Arc))
            if data,err:=vm.reserve(size); err==nil {
                if vm.commit(raw_data(data),size)==nil {
                    chunk.arcs=([^]Cleanup_Arc)(raw_data(data))[:length]
                    chunk.mapped=true
                } else { vm.release(raw_data(data),size) }
            }
        }
        if !chunk.mapped { chunk.arcs=make([]Cleanup_Arc,length,heap) }
        bench_add(.row_pool_reserved,len(chunk.arcs)*size_of(Cleanup_Arc))
        bench_add(.row_pool_allocations,2)
        if n>=capacity && head!=nil {
            chunk.next=head.next; head.next=chunk
        } else {
            chunk.next=head; p.pages[i]=chunk
        }
        head=chunk
    }
    head.used+=n
    return head.arcs[head.used-n:head.used]
}

memory_row_release :: proc(p:^Memory_Row_Pool,i:int) {
    if i>=len(p.pages) { return }
    heap:=runtime.heap_allocator()
    for chunk:=p.pages[i]; chunk!=nil; {
        next:=chunk.next
        bench_add(.row_pool_used,chunk.used*size_of(Cleanup_Arc))
        if chunk.mapped { vm.release(raw_data(chunk.arcs),uint(len(chunk.arcs)*size_of(Cleanup_Arc))) }
        else { delete(chunk.arcs,heap) }
        free(chunk,heap)
        chunk=next
    }
    p.pages[i]=nil
}

memory_rows_discard_pending :: proc(image:^Memory_Row_Image) {
    for &p in image.pending {
        for _,i in p.pages { memory_row_release(&p,i) }
        delete(p.pages)
        p={}
    }
}
