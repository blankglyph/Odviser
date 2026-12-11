package engine

import "base:runtime"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:hash/xxhash"

VERIFY_GROUPS :: #config(ODVISER_VERIFY_GROUPS,false)
MEMORY_GROUPS :: VERIFY_GROUPS || #config(ODVISER_MEMORY_GROUPS,false)
VERIFY_CONNECTED :: #config(ODVISER_VERIFY_CONNECTED,false)
MEMORY_CONNECTED :: !MEMORY_GROUPS && (VERIFY_CONNECTED || #config(ODVISER_MEMORY_CONNECTED,false))
MEMORY_CHECKPOINT :: MEMORY_GROUPS || MEMORY_CONNECTED
MEMORY_GROUP_BYTES :: 64*mem.Megabyte

// A checkpoint is valid in a matching declaration namespace only. The entry
// and value binding is the identity permutation. Portable leaves can still
// relocate independently when this stronger admission test fails.
Memory_Procedure_Group :: struct {
    inputs, output:[]u8,
    checksum:u64,
    reads:map[int]string,
}
Memory_Group_Declaration :: struct {
    key,signature,package_path,foreign_link_name:string,
    kind:int,
    source:Source_Location,
    active,project,conditional,nested,callable,foreign_abi,test_file:bool,
}
Memory_Group_Inputs :: struct {
    parts:[dynamic]string,
    file_ends:[dynamic]int,
    prelude:[2][dynamic]Memory_Group_Link,
    declarations:[dynamic]Memory_Group_Declaration,
    procs:map[int]Cleanup_Proc,
    globals:map[string]int,
    index:Cleanup_Index,
    effects:Memory_Body_Effects,
    last:int,
}
Memory_Group_Link :: struct { from:int, edge:Cleanup_Edge }
Memory_Group_Span :: struct { entry,last,limit:int }
Memory_Group_Output :: struct {
    index:Cleanup_Index,
    effects:Memory_Body_Effects,
    spans:[dynamic]Memory_Group_Span,
    links:[dynamic]Memory_Group_Link,
    direct,library:map[Source_Location]int,
    positions:map[[2]int]int,
    count:int,
}
Memory_Group_Capture :: struct {
    out:Memory_Group_Output,
    last,skip,first_owner:int,
    started:i64,
    checking:bool,
}

memory_indirect_position :: proc(b:^Cleanup_Builder,record:^Cleanup_Indirect,entry,i:int)->int {
    when MEMORY_CHECKPOINT {
        if pos,ok:=b.replay_positions[{record.call,i}]; ok { return pos }
    }
    return cleanup_argument_position(b.catalog.entries[entry].params[:],record.signature,i,record.arg_names[i])
}

memory_group_read :: proc(b:^Cleanup_Builder,entry:int) {
    inc:=b.index.increment
    if inc==nil || inc.group_capture==nil || entry<=inc.group_capture.last { return }
    e:=&b.catalog.entries[entry]
    inc.current.group.reads[entry]=source_slice(e.file,e.body)
}

memory_group_link :: proc(g:^Memory_Group_Capture,from:int,edge:Cleanup_Edge) {
    if len(g.out.links)>=MEMORY_GROUP_BYTES/size_of(Memory_Group_Link) { g.out.count= -1; return }
    append(&g.out.links,Memory_Group_Link{from,edge})
}

// Compare logical records independent of map seeds, capacities and addresses.
// Both checks use the same transient-field policy as the persistent codec.
memory_group_equal :: proc(a,b:rawptr,p:^Memory_Wire_Type)->bool {
    switch p.kind {
    case .Unsupported,.Graph: return false
    case .Text: return (^string)(a)^==(^string)(b)^
    case .Scalar,.Integer: return slice.equal(mem.byte_slice(a,p.info.size),mem.byte_slice(b,p.info.size))
    case .Record:
        for f in p.fields {
            if !memory_group_equal(rawptr(uintptr(a)+f.offset),rawptr(uintptr(b)+f.offset),f.plan) { return false }
        }
    case .Map:
        x,y:=(^runtime.Raw_Map)(a),(^runtime.Raw_Map)(b)
        if runtime.map_len(x^)!=runtime.map_len(y^) { return false }
        it:=0
        for k,v in reflect.iterate_map(any{x,p.info.id},&it) {
            h:=p.map_info.key_hasher(k.data,runtime.map_seed(y^))
            other:=runtime.__dynamic_map_get(y,p.map_info,h,k.data)
            if other==nil || !memory_group_equal(v.data,other,p.elem) { return false }
        }
    case .Array,.Slice,.Dynamic:
        n,x,y:=p.count,a,b
        if p.kind!=.Array {
            l,r:=(^runtime.Raw_Slice)(a),(^runtime.Raw_Slice)(b)
            if l.len!=r.len { return false }
            n,x,y=l.len,l.data,r.data
        }
        for i in 0..<n {
            offset:=uintptr(i*p.elem.info.size)
            if !memory_group_equal(rawptr(uintptr(x)+offset),rawptr(uintptr(y)+offset),p.elem) { return false }
        }
    case .Object:
        x,y:=(^rawptr)(a)^,(^rawptr)(b)^
        if x==nil || y==nil { return x==y }
        return memory_group_equal(x,y,p.elem)
    }
    return true
}

memory_group_codec :: proc(b:^Cleanup_Builder,value:^$T,data:^[]u8,reading,compare:bool)->bool {
    heap:=runtime.heap_allocator()
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena,heap,heap); defer mem.dynamic_arena_destroy(&arena)
    w:=Memory_Wire{reading=reading,local_group=true,stop=b.index.stop}
    memory_wire_init(&w,&arena); defer memory_wire_destroy(&w)
    plan:=memory_wire_plan(&w,type_info_of(T))
    if w.failed { return false }
    if reading {
        if len(data^)==0 || len(data^)>MEMORY_GROUP_BYTES { return false }
        w.reader={data=data^,ok=true}; w.budget=len(data^)*16
        decoded:T
        if compare {
            context.allocator=w.scratch
            memory_wire_value(&w,&decoded,plan,0)
        } else {
            memory_wire_value(&w,&decoded,plan,0)
        }
        if memory_wire_stopped(&w) || w.reader.at!=len(data^) { return false }
        if compare { return memory_group_equal(value,&decoded,plan) }
        value^=decoded
    } else {
        w.writer.body=make([dynamic]u8,0,64*1024,heap); defer delete(w.writer.body)
        memory_wire_value(&w,value,plan,0)
        if memory_wire_stopped(&w) || len(w.writer.body)>MEMORY_GROUP_BYTES { return false }
        data^=slice.clone(w.writer.body[:],mem.dynamic_arena_allocator(&b.index.increment.arena))
    }
    return true
}

// The full declaration surface (including absent lookups) is a dependency.
// Only unwalked, top-level procedure interiors may vary. Recheck the actual
// ownership discovery and declaration bindings produced by the new prelude.
memory_group_inputs :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture,input:^Memory_Group_Inputs)->bool {
    c:=b.catalog
    if len(c.diagnostics)!=0 || len(c.files)!=len(c.sources) || len(b.procs)<2 { return false }
    context.allocator=b.work
    input^={procs=b.procs,globals=b.globals,index=b.index^,effects=b.effects}
    // The ordinary wire omits graph storage. Bind both ordered prelude
    // directions explicitly before accepting any body-relative endpoints.
    for graph,direction in ([2]Cleanup_Graph{b.index.forward,b.index.backward}) {
        for node in 1..=b.index.next {
            if node%4096==0 && cleanup_stopping(b.index) { return false }
            window:=cleanup_edges(graph,node)
            for arc in window.arcs {
                append(&input.prelude[direction],Memory_Group_Link{node,cleanup_bound(window,arc)})
            }
        }
    }
    left:=len(b.procs)/2
    cuts:=make(map[string][dynamic][2]int)
    for &e,i in c.entries {
        append(&input.declarations,Memory_Group_Declaration{
            e.key,e.signature,e.package_path,e.foreign_link_name,int(e.kind),e.source,
            e.active,e.project_source,e.conditional,e.nested_literal,e.callable,e.foreign_c_abi,e.test_file,
        })
        if i not_in b.procs { continue }
        if left>0 { left-=1; g.last=i; continue }
        if e.nested_literal || e.file==nil || e.body==nil { continue }
        lo,hi:=int(e.body.pos.offset),int(e.body.end.offset)
        ranges:=cuts[e.file.fullpath]
        if hi<=lo || hi>len(e.file.src) || lo<0 || len(ranges)>0 && lo<ranges[len(ranges)-1][1] { return false }
        append(&ranges,[2]int{lo,hi}); cuts[e.file.fullpath]=ranges
    }
    input.last=g.last
    for file,i in c.files {
        if file==nil || file.fullpath!=c.sources[i].path || cleanup_stopping(b.index) { return false }
        append(&input.parts,file.fullpath)
        start:=0
        for cut in cuts[file.fullpath] {
            append(&input.parts,file.src[start:cut[0]])
            start=cut[1]
        }
        append(&input.parts,file.src[start:])
        append(&input.file_ends,len(input.parts))
    }
    return true
}

memory_group_apply :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture,old:^Memory_Procedure_Group)->bool {
    idx:=b.index
    out:Memory_Group_Output
    if !memory_group_codec(b,&out,&old.output,true,false) { return false }
    if len(out.effects.channel_sites)>0 {
        context.allocator=b.work
        search:=Handoff_Search{b=b,bodies=make(map[int]^Handoff_Body)}
        for at,&op in out.effects.channel_sites {
            if op.site.entry<0 || op.site.entry>g.last { return false }
            op.call=handoff_call_at(handoff_body(&search,op.site.entry),at)
            if op.call==nil { return false }
            if op.kind==.Send {
                pos:=cleanup_argument_index(op.call.args,"data",1)
                if pos<0 { return false }
                op.payload=memory_argument(op.call.args[pos])
            }
        }
    }
    n,limit,last:=0,0,idx.next
    for i in 0..<len(b.catalog.entries) {
        if i>g.last { break }
        if i not_in b.procs { continue }
        if n>=len(out.spans) { return false }
        span:=out.spans[n]
        if span.entry!=i || span.last<last || span.limit<limit || span.limit>len(out.links) { return false }
        for link,j in out.links[limit:span.limit] {
            if j%4096==0 && cleanup_stopping(idx) { return false }
            if link.from<=0 || link.from>span.last || link.edge.to<=0 || link.edge.to>span.last ||
               link.edge.evidence<0 || link.edge.evidence>len(out.index.evidence) { return false }
        }
        n+=1; limit=span.limit; last=span.last
    }
    if n!=len(out.spans) || limit!=len(out.links) || last!=out.index.next || out.count<=0 || out.count>n { return false }
    when MEMORY_CONNECTED {
        if !memory_connected_valid(b,g,&out) { return false }
        memory_connected_growable(&out.index)
    }
    inc:=idx.increment
    // Keep generation-owned graph allocators, row support and cancellation.
    // Release the prelude's growable heap buffers before replacing their headers.
    delete(idx.evidence); delete(idx.fields); delete(idx.reads); delete(idx.stores)
    delete(idx.local_bindings); delete(idx.dereferences); delete(idx.borrow_uses); delete(idx.reference_accesses)
    delete(idx.order_field_inputs); delete(idx.order_exit_guards); delete(idx.order_guards); delete(idx.receiver_edges)
    saved:=idx^
    idx^=out.index
    idx.increment=inc; idx.row_build=saved.row_build; idx.stop=saved.stop
    idx.forward=saved.forward; idx.backward=saved.backward; idx.next=saved.next
    b.effects=out.effects; b.replay_positions=out.positions
    for at,id in out.direct { b.calls[at]=id }
    for at,id in out.library { b.library_calls[at]=id }
    limit=0
    for span,jj in out.spans {
        if cleanup_stopping(idx) { return true }
        memory_rows_owner(idx,.Body,&b.catalog.entries[span.entry])
        when MEMORY_CONNECTED {
            rows:=idx.row_build
            prev:=rows.old.producers[g.first_owner+jj]
            current:=&rows.out.producers[len(rows.out.producers)-1]
            current.base=prev.base
            current.links=prev.links
            rows.out.attached_values+=span.last-idx.next
            rows.out.attached_edges+=prev.links
            rows.out.links+=prev.links
            rows.out.shared_links+=prev.links
            rows.out.attached+=1
        }
        idx.next=span.last
        for link,j in out.links[limit:span.limit] {
            if j%4096==0 && cleanup_stopping(idx) { return true }
            e:=link.edge
            cleanup_link(idx,link.from,e.to,e.call,e.path,e.kind,e.evidence)
        }
        limit=span.limit
        if pos,ok:=inc.by_entry[span.entry]; ok {
            summary:=&inc.current.bodies[pos]
            prior:=memory_body_prior(inc,summary)
            if prior!=nil && prior.leaf>0 && prior.leaf<=len(inc.old_leaves) {
                leaf:=&inc.old_leaves[prior.leaf-1]
                if leaf.identity==summary.identity {
                    memory_leaf_keep(inc,summary,leaf)
                    inc.group_leaves+=1; inc.replayed_links+=len(leaf.links)
                }
            }
        }
    }
    when MEMORY_CONNECTED { memory_connected_attach(idx) }
    inc.current.group=old^
    inc.group_hits=out.count; g.skip=g.last+1
    bench_add(.group_hits,out.count); bench_add(.body_replays,out.count)
    bench_add(.group_links,limit); bench_add(.group_bytes,len(old.inputs)+len(old.output))
    return true
}

memory_group_begin :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture) {
    inc:=b.index.increment
    if inc==nil || !inc.active || b.index.measure_selectors || b.index.batch!=nil { return }
    when MEMORY_CONNECTED {
        if !memory_connected_begin(b,g) { return }
    }
    clock:=bench_now()
    input:Memory_Group_Inputs
    if !memory_group_inputs(b,g,&input) { bench_add(.group_declines,1); return }
    bench_add(.group_candidates,len(b.procs)/2)
    old:=&inc.prior_group
    valid:=len(old.inputs)>0 && old.checksum==xxhash.XXH64(old.output,xxhash.XXH64(old.inputs,0)) &&
           memory_group_codec(b,&input,&old.inputs,true,true)
    if valid {
        for id,text in old.reads {
            if id<0 || id>=len(b.catalog.entries) { valid=false; break }
            e:=&b.catalog.entries[id]
            if text!=source_slice(e.file,e.body) { bench_add(.connected_reads,1); valid=false; break }
        }
    }
    bench_lap(.group_validate,&clock)
    if valid && !VERIFY_GROUPS && !VERIFY_CONNECTED {
        applied:=memory_group_apply(b,g,old)
        bench_lap(.group_replay,&clock)
        if applied { return }
        valid=false
    }
    if !valid && len(old.inputs)>0 { bench_add(.group_invalid,1) }
    g.checking=valid
    if valid { inc.current.group.inputs=old.inputs }
    else if !memory_group_codec(b,&input,&inc.current.group.inputs,false,false) { bench_add(.group_declines,1); return }
    inc.current.group.reads=make(map[int]string,mem.dynamic_arena_allocator(&inc.arena))
    g.out.spans.allocator=b.work; g.out.links.allocator=b.work
    inc.group_capture=g
    bench_lap(.group_capture,&clock)
    g.started=clock
}

memory_group_step :: proc(b:^Cleanup_Builder,g:^Memory_Group_Capture,i:int)->bool {
    if i<g.skip { return true }
    inc:=b.index.increment
    if inc==nil || inc.group_capture==nil { return false }
    o:=&g.out
    if n:=len(o.spans); n>0 { o.spans[n-1].last=b.index.next; o.spans[n-1].limit=len(o.links) }
    if i<=g.last { append(&o.spans,Memory_Group_Span{entry=i}); return false }
    inc.group_capture=nil
    bench_lap(.group_walk,&g.started)
    group:=&inc.current.group
    ok:=false
    defer { if !ok { group^={}; bench_add(.group_declines,1) } }
    if o.count<0 || cleanup_stopping(b.index) { return false }
    o.positions=make(map[[2]int]int,b.work)
    for &call in b.index.indirect {
        if call.signature==nil || call.signature.params==nil { continue }
        for name,j in call.arg_names {
            if name!="" { o.positions[{call.call,j}]=cleanup_parameter_position(call.signature,nil,name) }
        }
    }
    o.count=inc.walked+inc.replayed
    // Independent records are smaller and relocate across earlier edits.
    if o.count==len(inc.current.leaves) && !g.checking { return false }
    o.index=b.index^; o.effects=b.effects
    o.direct=make(map[Source_Location]int,b.work); o.library=make(map[Source_Location]int,b.work)
    for at in b.selected_groups {
        if id,found:=b.calls[at]; found { o.direct[at]=id }
        if id,found:=b.library_calls[at]; found { o.library[at]=id }
    }
    if g.checking {
        same:=memory_group_codec(b,o,&inc.prior_group.output,true,true)
        if cleanup_stopping(b.index) { return false }
        assert(same,"procedure group differs from independent body walks")
        inc.group_checked=o.count; bench_add(.group_verified,o.count)
        bench_lap(.group_check,&g.started)
    }
    when MEMORY_CONNECTED { if g.checking { memory_connected_compare(b.index) } }
    if !memory_group_codec(b,o,&group.output,false,false) { return false }
    group.checksum=xxhash.XXH64(group.output,xxhash.XXH64(group.inputs,0))
    when MEMORY_CONNECTED { memory_connected_save(b,g,group) }
    bench_add(.group_bytes,len(group.inputs)+len(group.output)); bench_add(.group_links,len(o.links))
    bench_lap(.group_capture,&g.started)
    ok=true
    return false
}
