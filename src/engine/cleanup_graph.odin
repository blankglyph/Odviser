package engine

import "core:mem"

// Most links only transfer a value, optionally across a call. Store
// those in two words. On local annotated links both directions share the
// immutable metadata, with the sign of the endpoint selecting its form.
Cleanup_Arc :: struct {
    endpoint:int,
    using payload:struct #raw_union { call:int, detail:^Cleanup_Arc_Detail },
}
Cleanup_Arc_Detail :: struct { call,path:int, kind:Cleanup_Edge_Kind, evidence:int }
cleanup_arc :: #force_inline proc(edge:Cleanup_Edge,allocator:mem.Allocator) -> Cleanup_Arc {
    if edge.kind==.Flow && edge.evidence==0 && edge.path==0 {
        arc:=Cleanup_Arc{endpoint=edge.to}; arc.call=edge.call
        return arc
    }
    detail:=new(Cleanup_Arc_Detail,allocator)
    detail^={edge.call,edge.path,edge.kind,edge.evidence}
    arc:=Cleanup_Arc{endpoint= -edge.to}
    arc.detail=detail
    return arc
}
cleanup_expand :: #force_inline proc(arc:Cleanup_Arc) -> Cleanup_Edge {
    if arc.endpoint>=0 { return {to=arc.endpoint,call=arc.call} }
    d:=arc.detail
    return {-arc.endpoint,d.call,d.path,d.kind,d.evidence}
}
cleanup_reverse :: #force_inline proc(arc:Cleanup_Arc,from:int,allocator:mem.Allocator) -> Cleanup_Arc {
    reverse:=arc
    if arc.endpoint>=0 { reverse.endpoint=from; reverse.call= -arc.call }
    else {
        reverse.endpoint= -from
        if arc.detail.call!=0 {
            reverse.detail=new(Cleanup_Arc_Detail,allocator)
            reverse.detail^=arc.detail^; reverse.detail.call= -arc.detail.call
        }
    }
    return reverse
}

// Value IDs are consecutive. Allocate rows a page at a time so growing
// the table neither rehashes it nor copies millions of row descriptors.
Cleanup_Adjacency :: struct { buffer:[]Cleanup_Arc, count:int }
Cleanup_Graph_Page :: [1024]Cleanup_Adjacency
Cleanup_Graph :: struct { pages:[dynamic]^Cleanup_Graph_Page, allocator:mem.Allocator, bindings:^Cleanup_Bindings }

cleanup_edges :: #force_inline proc(g:Cleanup_Graph,value:int) -> Cleanup_Edges {
    if value<0 { return {} }
    page:=value/len(Cleanup_Graph_Page)
    if page>=len(g.pages) || g.pages[page]==nil { return {} }
    row:=&g.pages[page][value%len(Cleanup_Graph_Page)]
    return {row.buffer[:row.count],cleanup_shift(g.bindings,value)}
}

cleanup_graph_row :: #force_inline proc(g:^Cleanup_Graph,value:int) -> ^Cleanup_Adjacency {
    page:=value/len(Cleanup_Graph_Page)
    if page>=len(g.pages) {
        if g.pages.allocator.procedure==nil { g.pages.allocator=g.allocator }
        if page>=cap(g.pages) { reserve(&g.pages,max(page+1,2*cap(g.pages))) }
        resize(&g.pages,page+1)
    }
    if g.pages[page]==nil { g.pages[page]=new(Cleanup_Graph_Page,g.pages.allocator) }
    return &g.pages[page][value%len(Cleanup_Graph_Page)]
}
cleanup_insert_edge :: proc(g:^Cleanup_Graph,value:int,edge:Cleanup_Arc,b:^Memory_Row_Build,d:int) {
    row:=cleanup_graph_row(g,value)
    if row.count==len(row.buffer) {
        buffer:=memory_row_buffer(b,d,value,max(1,2*row.count),g.allocator)
        bench_add(.graph_temp_allocations,1); bench_add(.graph_temp_bytes,len(buffer)*size_of(Cleanup_Arc))
        copy(buffer,row.buffer); row.buffer=buffer
    }
    row.buffer[row.count]=edge; row.count+=1
}

// Ordered field construction reads the pre-existing writes and emits links
// between versions. Its links are first consumed by cleanup_field_origins.
// Pack a bounded batch of affected rows into one allocation, retaining the
// original append order in both directions (including parallel call edges).
Cleanup_Buffered_Link :: struct { from:int, edge:Cleanup_Arc }
Cleanup_Pending_Row :: struct { row:^Cleanup_Adjacency, original,endpoint:int }
Cleanup_Edge_Batch :: struct {
    links:[dynamic]Cleanup_Buffered_Link,
    rows:[dynamic]Cleanup_Pending_Row,
    events:[dynamic]struct { from:int, edge:Cleanup_Edge },
}
CLEANUP_EDGE_BATCH_SIZE :: 32_768

cleanup_flush_edges :: proc(idx:^Cleanup_Index) {
    b:=idx.batch
    if len(b.events)>0 {
        // The resident builder encodes only the directions it has to replace.
        // Preserve the ordinary batch's visibility boundary and order.
        annotated:=0
        for event in b.events {
            memory_rows_link(idx,event.from,event.edge)
            when MEMORY_BENCH {
                if event.edge.kind!=.Flow || event.edge.evidence!=0 || event.edge.path!=0 { annotated+=1 }
            }
        }
        bench_add(.graph_batch_details_avoided,annotated)
        clear(&b.events)
        return
    }
    if len(b.links)==0 { return }
    for link in b.links {
        for row,d in ([2]^Cleanup_Adjacency{cleanup_graph_row(&idx.forward,link.from),cleanup_graph_row(&idx.backward,abs(link.edge.endpoint))}) {
            // During this exclusive sizing pass, negative counts mark a
            // touched row and encode minus its final length. No reader
            // sees the mark. Restore every length before writing links.
            if row.count>=0 {
                append(&b.rows,Cleanup_Pending_Row{row,row.count,link.from if d==0 else -abs(link.edge.endpoint)})
                row.count= -row.count
            }
            row.count-=1
        }
    }
    size:=0
    for item in b.rows {
        required:= -item.row.count
        if required>len(item.row.buffer) { size+=max(required,2*item.original) }
    }
    block:=make([]Cleanup_Arc,size if idx.row_build==nil else 0,idx.forward.allocator)
    bench_add(.graph_temp_allocations,1); bench_add(.graph_temp_bytes,size*size_of(Cleanup_Arc))
    for item in b.rows {
        row:=item.row
        required:= -row.count; row.count=item.original
        if required<=len(row.buffer) { continue }
        n:=max(required,2*row.count)
        if idx.row_build!=nil {
            block=memory_row_buffer(idx.row_build,int(item.endpoint<0),abs(item.endpoint),n,idx.forward.allocator)
        }
        copy(block[:n],row.buffer[:row.count])
        row.buffer=block[:n]; block=block[n:]
    }
    for link in b.links {
        to:=abs(link.edge.endpoint)
        outgoing:=&idx.forward.pages[link.from/len(Cleanup_Graph_Page)][link.from%len(Cleanup_Graph_Page)]
        incoming:=&idx.backward.pages[to/len(Cleanup_Graph_Page)][to%len(Cleanup_Graph_Page)]
        outgoing.buffer[outgoing.count]=link.edge; outgoing.count+=1
        reverse:=cleanup_reverse(link.edge,link.from,idx.forward.allocator)
        incoming.buffer[incoming.count]=reverse; incoming.count+=1
    }
    clear(&b.links); clear(&b.rows)
}
