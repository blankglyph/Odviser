package engine

import "base:runtime"
import "core:compress/lz4"
import "core:fmt"
import "core:hash/xxhash"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"

// The manifest orders immutable records. No filesystem path comes from disk.
// Field references, interned strings and shared objects retain generation
// identity. Graph records use only signed endpoints and integer metadata.
Memory_Section :: enum u64 { Index, Forward, Backward, Overview, Dependencies }
Memory_Part :: struct {
    section:Memory_Section,
    first_page,size,stored,digest,encoded:u64,
}
MEMORY_GRAPH_GROUP_PAGES :: 128
MEMORY_PART_BYTES :: 4*MEMORY_WIRE_WINDOW
MEMORY_MANIFEST_BYTES :: 16*mem.Megabyte
MEMORY_COMPRESS :: #config(ODVISER_MEMORY_COMPRESS,true)

Memory_Part_Storage :: struct {
    index:^Cleanup_Index,
    dir:string, owner:Project_Root,
    section:Memory_Section,
    first_page:u64,
    records:[dynamic]Memory_Part,
    cursor:int,
    largest_value:int, // idx.next follows both graphs on the wire
    codec:^lz4.LZ4,
    packed:[]u8,
    keep:map[string]bool,
}

memory_section :: proc(w:^Memory_Wire,section:Memory_Section,first_page:=0) {
    if w.reading {
        if w.reader.at!=len(w.reader.data) { w.failed=true }
    } else { memory_wire_flush(w) }
    w.storage.section=section
    w.storage.first_page=u64(first_page)
}

memory_part_name :: proc(p:Memory_Part)->string {
    return fmt.aprintf("%016x%016x.bin",p.digest,p.encoded)
}

memory_part_read :: proc(path:string,bytes:[]u8,digest:u64)->bool {
    if validate_plain_path(path)!="" { return false }
    leaf,status:=os.lstat(path,context.temp_allocator)
    if status!=nil || leaf.type!=.Regular { return false }
    file,err:=os.open(path); if err!=nil { return false }
    defer os.close(file)
    stat,failure:=os.fstat(file,context.temp_allocator)
    if failure!=nil || stat.type!=.Regular || stat.size!=i64(len(bytes)) { return false }
    n,read_err:=os.read_full(file,bytes)
    return read_err==nil && n==len(bytes) && xxhash.XXH64(bytes)==digest
}

memory_publish_file :: proc(path:string,data:[]u8,owner:Project_Root,stop:^bool)->bool {
    file,tmp,failure:=open_metadata_stage(path,context.allocator,owner)
    if failure!="" { return false }
    defer remove_metadata(tmp,owner)
    n,err:=os.write(file,data)
    ok:=err==nil && n==len(data) && os.sync(file)==nil
    if os.close(file)!=nil || !ok || stop!=nil && sync.atomic_load(stop) { return false }
    if validate_plain_path(path)!="" { return false }
    return publish_staged_metadata(tmp,path,true,false,owner)==""
}

memory_store_part :: proc(w:^Memory_Wire,raw:[]u8)->bool {
    context.allocator=w.scratch
    s:=&w.storage
    if len(s.records)>=MEMORY_MANIFEST_BYTES/size_of(Memory_Part) { return false }
    data:=raw
    digest:=xxhash.XXH64(raw)
    when MEMORY_COMPRESS {
        if len(raw)>=4096 {
            if s.codec==nil { s.codec=new(lz4.LZ4) }
            if need:=lz4.compress_block_bound(len(raw)); len(s.packed)<need {
                delete(s.packed,runtime.heap_allocator())
                s.packed=make([]u8,need,runtime.heap_allocator())
            }
            n,err:=lz4.compress_block(s.codec,s.packed,raw,.Fastest)
            if err==nil && n>0 && n<len(raw)-len(raw)/8 { data=s.packed[:n] }
        }
    }
    record:=Memory_Part{s.section,s.first_page,u64(len(raw)),u64(len(data)),digest,digest}
    if len(data)!=len(raw) { record.encoded=xxhash.XXH64(data) }
    name:=memory_part_name(record)
    path:=join_path(s.dir,name)
    if name not_in s.keep {
        reused:=false
        if os.exists(path) {
            if len(w.window)<len(data) {
                delete(w.window,runtime.heap_allocator())
                w.window=make([]u8,MEMORY_PART_BYTES,runtime.heap_allocator())
            }
            reused=memory_part_read(path,w.window[:len(data)],record.encoded) && string(data)==string(w.window[:len(data)])
        }
        if !reused && !memory_publish_file(path,data,s.owner,w.stop) { return false }
        if reused { bench_add(.memory_reused_parts,1) }
        s.keep[name]=true
    }
    append(&s.records,record)
    bench_add(.memory_parts,1)
    bench_add(.memory_raw_bytes,len(raw))
    bench_add(.memory_stored_bytes,len(data))
    return true
}

// Check the entire bounded record before exposing its first byte
// to the decoder. Validate both the stored representation and expansion.
memory_fetch_part :: proc(w:^Memory_Wire)->[]u8 {
    context.allocator=w.scratch
    s:=&w.storage
    if s.cursor>=len(s.records) { return nil }
    p:=s.records[s.cursor]
    if p.section!=s.section || p.first_page!=s.first_page || int(p.size)>w.unread { return nil }
    out:=w.window[:int(p.size)]
    data:=out
    if p.stored!=p.size { data=s.packed[:int(p.stored)] }
    if !memory_part_read(join_path(s.dir,memory_part_name(p)),data,p.encoded) { return nil }
    if p.stored!=p.size {
        n,err:=lz4.decompress_block(out,data)
        if err!=nil || n!=len(out) || xxhash.XXH64(out)!=p.digest { return nil }
    }
    s.cursor+=1
    return out
}

// Reclaim only the exact record namespace after the manifest commits.
// Readers racing collection either finish the old generation or miss.
memory_collect_parts :: proc(w:^Memory_Wire) {
    context.allocator=w.scratch
    s:=&w.storage
    if validate_plain_path(s.dir)!="" { return }
    entries,err:=os.read_all_directory_by_path(s.dir,context.allocator)
    if err!=nil { return }
    for entry in entries {
        if memory_wire_stopped(w) { return }
        name:=entry.name
        if entry.type!=.Regular || len(name)!=36 || !strings.has_suffix(name,".bin") || name in s.keep { continue }
        valid:=true
        for c in name[:32] { if !(c>='0' && c<='9' || c>='a' && c<='f') { valid=false; break } }
        if valid && validate_plain_path(entry.fullpath)=="" { _=remove_metadata(entry.fullpath,s.owner) }
    }
}

// POSIX file locks are process scoped. Avoid opening the lock twice in
// one process and never block editor cancellation waiting for a writer.
memory_writer_mutex:sync.Mutex
memory_writers:map[string]bool
memory_writer_claim :: proc(path:string)->bool {
    sync.mutex_lock(&memory_writer_mutex); defer sync.mutex_unlock(&memory_writer_mutex)
    if path in memory_writers { return false }
    context.allocator=runtime.heap_allocator()
    memory_writers[path]=true
    return true
}
memory_writer_release :: proc(path:string) {
    sync.mutex_lock(&memory_writer_mutex); defer sync.mutex_unlock(&memory_writer_mutex)
    delete_key(&memory_writers,path)
    if len(memory_writers)==0 { delete(memory_writers); memory_writers=nil }
}

save_memory_cache :: proc(path:string,key:u64,idx:^Cleanup_Index,o:^Memory_Overview,stop:^bool=nil,owner:=Project_Root{}) -> bool {
    bench_begin:=bench_now(); defer bench_end(.memory_save,bench_begin)
    if path=="" || o.interrupted || cleanup_stopping(idx) || stop!=nil && sync.atomic_load(stop) { return false }
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    dir:=cat(path,".parts")
    if validate_plain_path(path)!="" || validate_plain_path(dir)!="" { return false }
    identity:=canonical_path(path)
    if !memory_writer_claim(identity) { return false }
    defer memory_writer_release(identity)
    lock,failure:=open_metadata_lock(cat(path,".lock"),owner)
    if failure!="" { return false }
    defer os.close(lock)
    if !try_lock_memory_cache(lock) || ensure_cache_ignore(filepath.dir(path),owner)!="" { return false }
    w:=Memory_Wire{stop=stop,storage={dir=dir,owner=owner}}
    memory_wire_init(&w,&scratch); defer memory_wire_destroy(&w)
    w.writer.body=make([dynamic]u8,0,MEMORY_PART_BYTES,heap)
    defer { delete(w.writer.body); delete(w.window,heap); delete(w.storage.packed,heap) }
    when MEMORY_BENCH { bench_storage.rss_before_save=bench_resident() }
    bt_encode:=bench_now()
    if idx.increment!=nil {
        memory_section(&w,.Dependencies)
        memory_wire_dependencies(&w,&idx.increment.current)
        clear(&w.writer.ids)
        memory_section(&w,.Index)
    }
    memory_wire_snapshot(&w,idx,o)
    memory_wire_flush(&w)
    bench_end(.encode,bt_encode)
    when MEMORY_BENCH { bench_storage.wire_capacity=cap(w.writer.body)+len(w.window)+len(w.storage.packed) }
    if memory_wire_stopped(&w) || len(w.storage.records)==0 { return false }
    body:=mem.slice_to_bytes(w.storage.records[:])
    header:=Memory_Cache_Header{MEMORY_CACHE_MAGIC,MEMORY_CACHE_REVISION,key,u64(len(body)),xxhash.XXH64(body,key)}
    manifest:=make([]u8,size_of(header)+len(body))
    copy(manifest,mem.ptr_to_bytes(&header)); copy(manifest[size_of(header):],body)
    if !memory_publish_file(path,manifest,owner,stop) { return false }
    bench_add(.memory_saves,1)
    memory_collect_parts(&w)
    return true
}

memory_read_manifest :: proc(w:^Memory_Wire,path:string,key:u64,previous:^u64=nil)->bool {
    context.allocator=w.scratch
    leaf,status:=os.lstat(path,context.temp_allocator)
    if status!=nil || leaf.type!=.Regular { return false }
    file,err:=os.open(path); if err!=nil { return false }
    defer os.close(file)
    header:Memory_Cache_Header
    n,failure:=os.read_full(file,mem.ptr_to_bytes(&header))
    if failure!=nil || n!=size_of(header) || header.magic!=MEMORY_CACHE_MAGIC || header.revision!=MEMORY_CACHE_REVISION ||
       previous==nil && header.key!=key || header.size==0 || header.size>MEMORY_MANIFEST_BYTES || header.size%size_of(Memory_Part)!=0 { return false }
    stat,stat_err:=os.fstat(file,context.temp_allocator)
    if stat_err!=nil || stat.type!=.Regular || stat.size!=i64(size_of(header))+i64(header.size) { return false }
    s:=&w.storage
    s.records=make([dynamic]Memory_Part,int(header.size)/size_of(Memory_Part))
    body:=mem.slice_to_bytes(s.records[:])
    n,failure=os.read_full(file,body)
    if failure!=nil || n!=len(body) || xxhash.XXH64(body,header.key)!=header.checksum { return false }
    if previous!=nil { previous^=header.key }
    largest,packed:=0,0
    for p in s.records {
        if p.size==0 || p.size>MEMORY_PART_BYTES || p.stored==0 || p.stored>p.size ||
           u64(p.section)>u64(max(Memory_Section)) || p.size==p.stored && p.digest!=p.encoded { return false }
        if int(p.size)>max(int)/16-w.unread || memory_wire_stopped(w) { return false }
        // Reject missing and short records before allocating the destination.
        if previous==nil || p.section==.Dependencies {
            info,part_err:=os.lstat(join_path(s.dir,memory_part_name(p)),context.temp_allocator)
            if part_err!=nil || info.type!=.Regular || info.size!=i64(p.stored) { return false }
        }
        w.unread+=int(p.size)
        largest=max(largest,int(p.size))
        if p.size!=p.stored { packed=max(packed,int(p.stored)) }
    }
    w.budget=max(32*mem.Megabyte,w.unread*16)
    w.window=make([]u8,largest)
    if packed>0 { s.packed=make([]u8,packed) }
    when MEMORY_BENCH { bench_storage.wire_capacity=largest+packed }
    return true
}

// On failure neither root escapes. The worker discards the destination
// arena before rebuilding. Opening a snapshot never needs write access.
load_memory_cache :: proc(path:string,key:u64,idx:^Cleanup_Index,o:^Memory_Overview,stop:^bool=nil) -> bool {
    bench_begin:=bench_now(); defer bench_end(.memory_load,bench_begin)
    if path=="" || stop!=nil && sync.atomic_load(stop) || validate_plain_path(path)!="" { return false }
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    w:=Memory_Wire{reading=true,stop=stop}
    memory_wire_init(&w,&scratch); defer memory_wire_destroy(&w)
    w.storage.dir=fmt.aprintf("%s.parts",path,allocator=w.scratch)
    if validate_plain_path(w.storage.dir)!="" || !memory_read_manifest(&w,path,key) { return false }
    loaded:Cleanup_Index; overview:Memory_Overview
    bt_decode:=bench_now()
    // The dependency stream has no shared dictionary or object IDs.
    // Exact hits verify its bytes without retaining the replay tables.
    memory_section(&w,.Dependencies)
    for w.storage.cursor<len(w.storage.records) && w.storage.records[w.storage.cursor].section==.Dependencies {
        if !memory_wire_fill(&w) { return false }
        w.reader.at=len(w.reader.data)
    }
    memory_section(&w,.Index)
    memory_wire_snapshot(&w,&loaded,&overview)
    bench_end(.decode,bt_decode)
    if memory_wire_stopped(&w) || memory_wire_remaining(&w)!=0 || w.storage.cursor!=len(w.storage.records) ||
       len(loaded.allocations)!=len(overview.allocations) || overview.interrupted { return false }
    idx^=loaded; o^=overview
    bench_add(.memory_loads,1)
    return true
}
