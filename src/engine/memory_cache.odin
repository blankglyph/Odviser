package engine

import "base:runtime"
import "core:hash/xxhash"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:reflect"
import "core:sync"

// A static overview and its query index form one snapshot. Their integer IDs
// refer to each other and to catalog entries in this exact order. Bump the
// revision for changes to analyzer semantics or the on-disk representation.
MEMORY_CACHE_REVISION :: 18 // Zero storage, guarded recursion and explicit analysis completeness.
MEMORY_CACHE_MAGIC :: u64(0x314d454d4956444f) // ODVIMEM1
MEMORY_CACHE_MAX_FILE :: 512 * mem.Megabyte
Memory_Cache_Header :: struct { magic,revision,key,size,checksum:u64 }

memory_cache_path :: proc(root:string,include_tests:bool) -> string {
    name:="memory-tests.bin" if include_tests else "memory.bin"
    return join_path(project_cache_dir(root),name)
}

memory_cache_key :: proc(c:^Catalog,include_tests:bool) -> u64 {
    bench_begin:=bench_now(); defer bench_end(.memory_key,bench_begin)
    key:=index_order_append(c.analysis_configuration,c.root)
    key=index_order_append(key,ODIN_VERSION_HASH)
    key=index_order_append(key,c.build_target)
    for define in c.build_defines { key=index_order_append(key,define) }
    tests:=include_tests
    key=xxhash.XXH64(mem.ptr_to_bytes(&tests),key)
    for &source in c.sources {
        key=index_order_append(key,source.path)
        identity:=[2]u64{u64(source.size),source.hash}
        key=xxhash.XXH64(mem.ptr_to_bytes(&identity),key)
    }
    for &entry in c.entries {
        key=index_order_append(key,entry.key)
        identity:=[3]int{entry.source.offset,entry.source.end_offset,int(entry.kind)}
        key=xxhash.XXH64(mem.ptr_to_bytes(&identity),key)
        flags:=[5]bool{entry.active,entry.conditional,entry.project_source,entry.test_file,entry.nested_literal}
        key=xxhash.XXH64(mem.ptr_to_bytes(&flags),key)
    }
    return key
}

// Only logical values cross processes. Derive a small traversal plan from
// the two root types to keep new fields in the round trip. Raw addresses,
// map buckets, spare capacity, ASTs and allocator procedures are never saved.
Memory_Wire_Kind :: enum { Unsupported, Scalar, Integer, Text, Record, Array, Slice, Dynamic, Map, Object, Graph }
Memory_Wire_Field :: struct { offset:uintptr, plan:^Memory_Wire_Type }
Memory_Wire_Type :: struct {
    kind:Memory_Wire_Kind, info:^runtime.Type_Info,
    fields:[]Memory_Wire_Field, key,elem:^Memory_Wire_Type,
    count:int, map_info:^runtime.Map_Info,
}
Memory_Wire_Object :: struct { data:rawptr, plan:^Memory_Wire_Type }
Memory_Wire :: struct {
    reading,failed:bool, stop:^bool, budget:int,
    reader:Cache_Reader, writer:Cache_Writer,
    file:^os.File, window:[]u8, unread,written:int, hash:xxhash.XXH64_state,
    strings:[dynamic]string, object_ids:map[rawptr]int, objects:[dynamic]Memory_Wire_Object,
    plans:map[typeid]^Memory_Wire_Type, scratch:mem.Allocator,
}
memory_wire_plan :: proc(w:^Memory_Wire,info:^runtime.Type_Info) -> ^Memory_Wire_Type {
    if plan,known:=w.plans[info.id]; known { return plan }
    plan:=new(Memory_Wire_Type,w.scratch); plan.info=info; w.plans[info.id]=plan
    if info.id==Cleanup_Graph { plan.kind=.Graph; return plan }
    #partial switch t in runtime.type_info_base(info).variant {
    case ^runtime.Type_Info_Integer when RTTI_POINTER_VARIANTS else runtime.Type_Info_Integer,
         ^runtime.Type_Info_Enum when RTTI_POINTER_VARIANTS else runtime.Type_Info_Enum:
        plan.kind=.Integer if info.size==size_of(i64) else .Scalar
    case ^runtime.Type_Info_Boolean when RTTI_POINTER_VARIANTS else runtime.Type_Info_Boolean,
         ^runtime.Type_Info_Bit_Set when RTTI_POINTER_VARIANTS else runtime.Type_Info_Bit_Set:
        plan.kind=.Scalar
    case ^runtime.Type_Info_String when RTTI_POINTER_VARIANTS else runtime.Type_Info_String:
        if !t.is_cstring { plan.kind=.Text }
    case ^runtime.Type_Info_Struct when RTTI_POINTER_VARIANTS else runtime.Type_Info_Struct:
        if .raw_union in t.flags { break }
        plan.kind=.Record
        fields:=make([]Memory_Wire_Field,t.field_count,w.scratch)
        used:=0
        for i in 0..<t.field_count {
            if t.tags[i]==`memory_cache:"transient"` { continue }
            fields[used]={t.offsets[i],memory_wire_plan(w,t.types[i])}; used+=1
        }
        plan.fields=fields[:used]
    case ^runtime.Type_Info_Pointer when RTTI_POINTER_VARIANTS else runtime.Type_Info_Pointer:
        if t.elem!=nil && (t.elem.id==Memory_Call_Path || t.elem.id==Allocator_Interface) {
            plan.kind=.Object; plan.elem=memory_wire_plan(w,t.elem)
        }
    case ^runtime.Type_Info_Array when RTTI_POINTER_VARIANTS else runtime.Type_Info_Array:
        plan.kind=.Array; plan.count=t.count; plan.elem=memory_wire_plan(w,t.elem)
    case ^runtime.Type_Info_Enumerated_Array when RTTI_POINTER_VARIANTS else runtime.Type_Info_Enumerated_Array:
        plan.kind=.Array; plan.count=t.count; plan.elem=memory_wire_plan(w,t.elem)
    case ^runtime.Type_Info_Slice when RTTI_POINTER_VARIANTS else runtime.Type_Info_Slice:
        plan.kind=.Slice; plan.elem=memory_wire_plan(w,t.elem)
    case ^runtime.Type_Info_Dynamic_Array when RTTI_POINTER_VARIANTS else runtime.Type_Info_Dynamic_Array:
        plan.kind=.Dynamic; plan.elem=memory_wire_plan(w,t.elem)
    case ^runtime.Type_Info_Map when RTTI_POINTER_VARIANTS else runtime.Type_Info_Map:
        plan.kind=.Map; plan.key=memory_wire_plan(w,t.key)
        plan.elem=memory_wire_plan(w,t.value); plan.map_info=t.map_info
    }
    if plan.kind==.Unsupported { w.failed=true }
    return plan
}
memory_wire_init :: proc(w:^Memory_Wire,arena:^mem.Dynamic_Arena) {
    w.scratch=mem.dynamic_arena_allocator(arena)
    w.plans=make(map[typeid]^Memory_Wire_Type,w.scratch)
    // The dictionaries grow with distinct records. Retire old buckets on
    // growth. Only the decoded contents outlive the wire operation.
    heap:=runtime.heap_allocator()
    w.writer.ids=make(map[string]u32,heap)
    w.strings.allocator=heap; w.objects.allocator=heap
    w.object_ids=make(map[rawptr]int,heap)
}
memory_wire_destroy :: proc(w:^Memory_Wire) {
    delete(w.writer.ids); delete(w.object_ids)
    delete(w.strings); delete(w.objects)
}
memory_wire_stopped :: proc(w:^Memory_Wire) -> bool {
    w.failed=w.failed || w.stop!=nil && sync.atomic_load(w.stop) || w.written+len(w.writer.body)>MEMORY_CACHE_MAX_FILE-size_of(Memory_Cache_Header)
    return w.failed
}
// Keep the wire format and the checked, atomic metadata publication path.
// A scalar varint needs at most ten bytes. Larger spans cross as many
// windows as necessary, including a single string larger than the window.
MEMORY_WIRE_WINDOW :: mem.Megabyte

memory_wire_flush :: proc(w:^Memory_Wire) {
    bytes:=w.writer.body[:]
    if memory_wire_stopped(w) || len(bytes)==0 { return }
    n,err:=os.write(w.file,bytes)
    if err!=nil || n!=len(bytes) || xxhash.XXH64_update(&w.hash,bytes)!=.None {
        w.failed=true
        return
    }
    w.written+=n
    clear(&w.writer.body)
}

memory_wire_remaining :: #force_inline proc(w:^Memory_Wire)->int {
    return w.unread+len(w.reader.data)-w.reader.at
}

memory_wire_fill :: proc(w:^Memory_Wire)->bool {
    if memory_wire_stopped(w) || w.unread<=0 { w.failed=true; return false }
    data:=w.window[:min(w.unread,len(w.window))]
    n,err:=os.read_full(w.file,data)
    if err!=nil || n!=len(data) || xxhash.XXH64_update(&w.hash,data)!=.None { w.failed=true; return false }
    w.reader={data=data,ok=true}
    w.unread-=n
    return true
}

memory_wire_byte :: #force_inline proc(w:^Memory_Wire)->u8 {
    if w.reader.at==len(w.reader.data) && !memory_wire_fill(w) { return 0 }
    b:=w.reader.data[w.reader.at]; w.reader.at+=1
    return b
}

memory_wire_uint :: #force_inline proc(w:^Memory_Wire,value:int) -> int {
    if w.reading {
        if len(w.reader.data)-w.reader.at>=5 {
            n:=cr_varuint(&w.reader); if !w.reader.ok { w.failed=true }; return n
        }
        n:u32
        for shift:u32=0; shift<=28; shift+=7 {
            b:=memory_wire_byte(w)
            if w.failed || shift==28 && b>15 { w.failed=true; return 0 }
            n|=u32(b&127)<<shift
            if b<128 { return int(n) }
        }
        w.failed=true; return 0
    }
    if value<0 || u64(value)>u64(max(u32)) { w.failed=true; return 0 }
    if len(w.writer.body)+5>cap(w.writer.body) { memory_wire_flush(w) }
    if w.failed { return 0 }
    cw_varuint(&w.writer,value); return value
}
memory_wire_extent :: proc(w:^Memory_Wire,count,stride:int) -> bool {
    if count<0 || stride<=0 || count>w.budget/stride { w.failed=true; return false }
    w.budget-=count*stride
    return true
}
memory_wire_bytes :: proc(w:^Memory_Wire,ptr:rawptr,size:int) {
    bytes:=mem.byte_slice(ptr,size)
    for len(bytes)>0 && !w.failed {
        if w.reading {
            if w.reader.at==len(w.reader.data) && !memory_wire_fill(w) { return }
            n:=copy(bytes,w.reader.data[w.reader.at:])
            w.reader.at+=n; bytes=bytes[n:]
        } else {
            if len(w.writer.body)==cap(w.writer.body) {
                memory_wire_flush(w)
                if w.failed { return }
            }
            n:=min(len(bytes),cap(w.writer.body)-len(w.writer.body))
            append(&w.writer.body,..bytes[:n])
            bytes=bytes[n:]
        }
    }
}
// Most node IDs, offsets and sentinel values take one to three bytes.
// Keep the full width for ordinary Odin integers, including loop bounds.
memory_wire_integer :: proc(w:^Memory_Wire,value:^i64) {
    if w.reading {
        n:u64
        for shift:u32=0; shift<=63; shift+=7 {
            b:=memory_wire_byte(w)
            if w.failed || shift==63 && b>1 { w.failed=true; return }
            n|=u64(b&127)<<shift
            if b<128 { value^=i64(n>>1) ~ -i64(n&1); return }
        }
        w.failed=true
    } else {
        if len(w.writer.body)+10>cap(w.writer.body) { memory_wire_flush(w) }
        if w.failed { return }
        n:=u64(value^<<1) ~ u64(value^>>63)
        for n>=128 { cw_u8(&w.writer,u8(n)|128); n>>=7 }
        cw_u8(&w.writer,u8(n))
    }
}
memory_wire_string :: proc(w:^Memory_Wire,value:^string) {
    if w.reading {
        id:=memory_wire_uint(w,0)
        if id>len(w.strings) { w.failed=true; return }
        if id==len(w.strings) {
            n:=memory_wire_uint(w,0)
            if w.failed || n>memory_wire_remaining(w) { w.failed=true; return }
            data:=make([]u8,n)
            memory_wire_bytes(w,raw_data(data),n)
            if w.failed { return }
            append(&w.strings,string(data))
        }
        value^=w.strings[id]
    } else {
        id,known:=w.writer.ids[value^]
        when MEMORY_BENCH {
            bench_storage.string_bytes+=len(value^)
            if !known { bench_storage.unique_string_bytes+=len(value^); bench_storage.unique_strings+=1 }
        }
        if !known {
            if u64(len(w.writer.ids))>u64(max(u32)) { w.failed=true; return }
            id=u32(len(w.writer.ids)); w.writer.ids[value^]=id
        }
        memory_wire_uint(w,int(id))
        if !known {
            memory_wire_uint(w,len(value^)); memory_wire_bytes(w,raw_data(value^),len(value^))
        }
    }
}
memory_wire_items :: proc(w:^Memory_Wire,ptr:rawptr,count:int,plan:^Memory_Wire_Type,depth:int) {
    if w.failed || count==0 { return }
    if plan.kind==.Scalar { memory_wire_bytes(w,ptr,count*plan.info.size); return }
    for i in 0..<count {
        if w.failed || i%4096==0 && memory_wire_stopped(w) { return }
        memory_wire_value(w,rawptr(uintptr(ptr)+uintptr(i*plan.info.size)),plan,depth)
    }
}
memory_wire_map :: proc(w:^Memory_Wire,m:^runtime.Raw_Map,p:^Memory_Wire_Type,depth:int) {
    count:=memory_wire_uint(w,runtime.map_len(m^))
    when MEMORY_BENCH {
        if !w.reading && count>0 {
            bench_storage.maps+=1
            bench_storage.map_payload+=count*(p.key.info.size+p.elem.info.size)
            bench_storage.map_reserved+=int(runtime.map_total_allocation_size(uintptr(runtime.map_cap(m^)),p.map_info))
        }
    }
    if w.reading { m.allocator=context.allocator }
    if count==0 || w.failed { return }
    if !w.reading {
        it:=0
        for key,value in reflect.iterate_map(any{m,p.info.id},&it) {
            if w.failed || it%4096==0 && memory_wire_stopped(w) { return }
            memory_wire_value(w,key.data,p.key,depth)
            memory_wire_value(w,value.data,p.elem,depth)
        }
        return
    }
    if count>memory_wire_remaining(w) || !memory_wire_extent(w,count,p.key.info.size+p.elem.info.size) { w.failed=true; return }
    // reserve takes bucket capacity. Account for the runtime load factor
    // to avoid a second table in the destination arena during decoding.
    // count is bounded by the remaining cache bytes above.
    room:=(u64(count)*100+runtime.MAP_LOAD_FACTOR-1)/runtime.MAP_LOAD_FACTOR
    if room>u64(max(int)) || runtime.map_reserve_dynamic(m,p.map_info,uintptr(room))!=nil { w.failed=true; return }
    // Reuse aligned temporary storage across entries, including nested maps.
    heap:=runtime.heap_allocator()
    key,key_err:=mem.alloc(p.key.info.size,p.key.info.align,heap); defer free(key,heap)
    value,value_err:=mem.alloc(p.elem.info.size,p.elem.info.align,heap); defer free(value,heap)
    if key_err!=nil || value_err!=nil { w.failed=true; return }
    for i in 0..<count {
        if i%4096==0 && memory_wire_stopped(w) { return }
        mem.zero(key,p.key.info.size); mem.zero(value,p.elem.info.size)
        memory_wire_value(w,key,p.key,depth); memory_wire_value(w,value,p.elem,depth)
        if w.failed { return }
        if runtime.__dynamic_map_set_without_hash(m,p.map_info,key,value)==nil { w.failed=true; return }
    }
    if runtime.map_len(m^)!=count { w.failed=true }
}
memory_wire_value :: proc(w:^Memory_Wire,ptr:rawptr,p:^Memory_Wire_Type,depth:int) {
    if w.failed { return }
    if depth>128 { w.failed=true; return }
    switch p.kind {
    case .Unsupported: w.failed=true
    case .Scalar: memory_wire_bytes(w,ptr,p.info.size)
    case .Integer: memory_wire_integer(w,(^i64)(ptr))
    case .Text: memory_wire_string(w,(^string)(ptr))
    case .Record:
        for f in p.fields { memory_wire_value(w,rawptr(uintptr(ptr)+f.offset),f.plan,depth+1) }
    case .Array: memory_wire_items(w,ptr,p.count,p.elem,depth+1)
    case .Slice,.Dynamic:
        a:=(^runtime.Raw_Slice)(ptr)
        count:=memory_wire_uint(w,a.len)
        when MEMORY_BENCH {
            if !w.reading {
                bench_storage.arrays+=count*p.elem.info.size
                if p.kind==.Dynamic { bench_storage.array_spare+=((^runtime.Raw_Dynamic_Array)(ptr).cap-count)*p.elem.info.size }
            }
        }
        if w.reading {
            if p.kind==.Dynamic {
                dynamic_array:=(^runtime.Raw_Dynamic_Array)(ptr)
                dynamic_array.cap=count; dynamic_array.allocator=context.allocator
            }
            if count==0 { return }
            if count>memory_wire_remaining(w) || !memory_wire_extent(w,count,p.elem.info.size) { w.failed=true; return }
            data,err:=mem.alloc(count*p.elem.info.size,p.elem.info.align)
            if err!=nil { w.failed=true; return }
            a.data=data; a.len=count
        }
        memory_wire_items(w,a.data,count,p.elem,depth+1)
    case .Map: memory_wire_map(w,(^runtime.Raw_Map)(ptr),p,depth+1)
    case .Graph: memory_wire_graph(w,(^Cleanup_Graph)(ptr))
    case .Object:
        slot:=(^rawptr)(ptr)
        if !w.reading {
            if slot^==nil { memory_wire_uint(w,0); return }
            if id,known:=w.object_ids[slot^]; known { memory_wire_uint(w,id); return }
            id:=len(w.object_ids)+1; w.object_ids[slot^]=id; memory_wire_uint(w,id)
        } else {
            id:=memory_wire_uint(w,0); if id==0 { return }
            if id<=len(w.objects) {
                object:=w.objects[id-1]
                if object.plan!=p || object.data==nil { w.failed=true; return }
                slot^=object.data; return
            }
            if id!=len(w.objects)+1 { w.failed=true; return }
            data,err:=mem.alloc(p.elem.info.size,p.elem.info.align); if err!=nil { w.failed=true; return }
            slot^=data
            append(&w.objects,Memory_Wire_Object{plan=p})
            memory_wire_value(w,slot^,p.elem,depth+1)
            w.objects[id-1].data=slot^
            return
        }
        memory_wire_value(w,slot^,p.elem,depth+1)
    }
}

// Store both adjacency orders: bounded witness searches observe their order.
// Pack all arcs of a page together on load. Only exceptional edges have extra
// metadata; encoded endpoints and calls are signed 32-bit value IDs.
memory_wire_signed :: #force_inline proc(w:^Memory_Wire,x:int) -> int {
    if w.reading { n:=u32(memory_wire_uint(w,0)); return int(n>>1) ~ -int(n&1) }
    if x<int(min(i32)) || x>int(max(i32)) { w.failed=true; return 0 }
    memory_wire_uint(w,int(u32(i32(x)<<1) ~ u32(i32(x)>>31))); return x
}
memory_wire_graph :: proc(w:^Memory_Wire,g:^Cleanup_Graph) {
    pages:=memory_wire_uint(w,len(g.pages))
    if w.reading {
        if pages>memory_wire_remaining(w) || !memory_wire_extent(w,pages,size_of(^Cleanup_Graph_Page)) { w.failed=true; return }
        g.allocator=context.allocator; g.pages=make([dynamic]^Cleanup_Graph_Page,pages)
    }
    for &page in g.pages {
        if memory_wire_stopped(w) { return }
        total:=0
        if !w.reading && page!=nil { for &row in page { total+=row.count } }
        total=memory_wire_uint(w,total)
        if total==0 { continue }
        block:[]Cleanup_Arc
        if w.reading {
            if total>(memory_wire_remaining(w))/2 { w.failed=true; return }
            if !memory_wire_extent(w,1,size_of(Cleanup_Graph_Page)) || !memory_wire_extent(w,total,size_of(Cleanup_Arc)) { return }
            page=new(Cleanup_Graph_Page); block=make([]Cleanup_Arc,total)
        }
        for &row in page {
            n:=memory_wire_uint(w,row.count)
            if w.reading {
                if n>len(block) { w.failed=true; return }
                row.count=n; row.buffer=block[:n]; block=block[n:]
            }
            for &arc in row.buffer[:n] {
                // Use locals so saving never writes through the live graph.
                endpoint:=memory_wire_signed(w,arc.endpoint)
                if endpoint>=0 {
                    call:=memory_wire_signed(w,arc.call)
                    if w.reading { arc.endpoint=endpoint; arc.call=call }
                } else {
                    d:=arc.detail
                    if w.reading { d=new(Cleanup_Arc_Detail); arc.endpoint=endpoint; arc.detail=d }
                    call:=memory_wire_signed(w,d.call); path:=memory_wire_uint(w,d.path)
                    kind:=memory_wire_uint(w,int(d.kind)); evidence:=memory_wire_uint(w,d.evidence)
                    if w.reading {
                        if kind>int(max(Cleanup_Edge_Kind)) { w.failed=true; return }
                        d^={call,path,Cleanup_Edge_Kind(kind),evidence}
                    }
                }
                if w.failed { return }
            }
        }
        if w.reading && len(block)!=0 { w.failed=true; return }
    }
}
memory_wire_snapshot :: proc(w:^Memory_Wire,idx:^Cleanup_Index,o:^Memory_Overview) {
    index_plan:=memory_wire_plan(w,type_info_of(Cleanup_Index))
    overview_plan:=memory_wire_plan(w,type_info_of(Memory_Overview))
    memory_wire_value(w,idx,index_plan,0)
    memory_wire_value(w,o,overview_plan,0)
}

save_memory_cache :: proc(path:string,key:u64,idx:^Cleanup_Index,o:^Memory_Overview,stop:^bool=nil,owner:=Project_Root{}) -> bool {
    bench_begin:=bench_now(); defer bench_end(.memory_save,bench_begin)
    if path=="" || o.interrupted || cleanup_stopping(idx) { return false }
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    w:=Memory_Wire{stop=stop}; memory_wire_init(&w,&scratch); defer memory_wire_destroy(&w)
    if ensure_cache_ignore(filepath.dir(path),owner)!="" { return false }
    file,tmp,failure:=open_metadata_stage(path,context.temp_allocator,owner)
    if failure!="" { return false }
    defer remove_metadata(tmp,owner)
    defer if file!=nil { os.close(file) }
    header:Memory_Cache_Header
    n,err:=os.write(file,mem.ptr_to_bytes(&header))
    if err!=nil || n!=size_of(header) { return false }
    w.file=file
    xxhash.XXH64_reset_state(&w.hash)
    w.writer.body=make([dynamic]u8,0,MEMORY_WIRE_WINDOW,heap); defer delete(w.writer.body)
    when MEMORY_BENCH { bench_storage.rss_before_save=bench_resident(); bench_storage.wire_capacity=cap(w.writer.body) }
    bt_encode:=bench_now()
    memory_wire_snapshot(&w,idx,o)
    memory_wire_flush(&w)
    bench_end(.encode,bt_encode)
    if memory_wire_stopped(&w) { return false }
    header={MEMORY_CACHE_MAGIC,MEMORY_CACHE_REVISION,key,u64(w.written),xxhash.XXH64_digest(&w.hash)}
    n,err=os.write_at(file,mem.ptr_to_bytes(&header),0)
    close_err:=os.close(file); file=nil
    if err!=nil || n!=size_of(header) || close_err!=nil || memory_wire_stopped(&w) { return false }
    saved:=publish_staged_metadata(tmp,path,true,false,owner)==""
    if saved { bench_add(.memory_saves,1) }
    return saved
}

// Both results are published together. The caller owns the destination arena
// and can discard any partial decode before falling back to fresh analysis.
load_memory_cache :: proc(path:string,key:u64,idx:^Cleanup_Index,o:^Memory_Overview,stop:^bool=nil) -> bool {
    bench_begin:=bench_now(); defer bench_end(.memory_load,bench_begin)
    if path=="" || validate_plain_path(path)!="" { return false }
    file,open_err:=os.open(path); if open_err!=nil { return false }; defer os.close(file)
    header:Memory_Cache_Header
    n,err:=os.read_full(file,mem.ptr_to_bytes(&header))
    if err!=nil || n!=size_of(header) || header.magic!=MEMORY_CACHE_MAGIC || header.revision!=MEMORY_CACHE_REVISION ||
       header.key!=key || header.size>MEMORY_CACHE_MAX_FILE || header.size==0 { return false }
    stat,stat_err:=os.fstat(file,context.temp_allocator)
    if stat_err!=nil || u64(stat.size)!=u64(size_of(header))+header.size { return false }
    heap:=runtime.heap_allocator()
    window:=make([]u8,min(int(header.size),MEMORY_WIRE_WINDOW),heap); defer delete(window,heap)
    when MEMORY_BENCH { bench_storage.wire_capacity=len(window) }
    // Reject corrupt files before allocating the object graph. Recheck the
    // bytes actually decoded as well, even if a file changes in place.
    w:=Memory_Wire{reading=true,stop=stop,file=file,window=window,unread=int(header.size),budget=max(32*mem.Megabyte,int(header.size)*16)}
    xxhash.XXH64_reset_state(&w.hash)
    for w.unread>0 { if !memory_wire_fill(&w) { return false } }
    if xxhash.XXH64_digest(&w.hash)!=header.checksum { return false }
    if _,seek_err:=os.seek(file,size_of(header),.Start); seek_err!=nil { return false }
    w.reader={}; w.unread=int(header.size)
    xxhash.XXH64_reset_state(&w.hash)
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    memory_wire_init(&w,&scratch); defer memory_wire_destroy(&w)
    loaded:Cleanup_Index; overview:Memory_Overview
    bt_decode:=bench_now()
    memory_wire_snapshot(&w,&loaded,&overview)
    bench_end(.decode,bt_decode)
    if memory_wire_stopped(&w) || memory_wire_remaining(&w)!=0 || xxhash.XXH64_digest(&w.hash)!=header.checksum || len(loaded.allocations)!=len(overview.allocations) { return false }
    idx^=loaded; o^=overview
    bench_add(.memory_loads,1)
    return true
}
