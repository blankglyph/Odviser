package acceptance

import "core:hash/xxhash"
import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"

@test
memory_cache_windows_preserve_large_and_repeated_strings :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    path:=e.memory_cache_path(test_root(t,"memory-windows"),false)
    idx:e.Cleanup_Index
    overview:e.Memory_Overview
    bytes:=make([]u8,2*e.MEMORY_PART_BYTES+13)
    for &b,i in bytes { b=u8(i%251) }
    idx.opaque_reasons[17]=string(bytes)
    idx.opaque_reasons[18]=string(bytes)
    idx.opaque_reasons[19]=""
    idx.names["tail"]=max(int)
    idx.names["negative"]=min(int)
    if !testing.expect(t,e.save_memory_cache(path,42,&idx,&overview)) { return }
    data,err:=os.read_entire_file(path,context.allocator)
    if !testing.expect(t,err==nil && len(data)>size_of(e.Memory_Cache_Header)) { return }
    header:e.Memory_Cache_Header
    copy(mem.ptr_to_bytes(&header),data)
    body:=data[size_of(header):]
    testing.expect_value(t,header.checksum,xxhash.XXH64(body,42))
    total:=u64(0)
    for p in transmute([]e.Memory_Part)body {
        testing.expect(t,p.size<=e.MEMORY_PART_BYTES)
        total+=p.size
    }
    testing.expect(t,total>2*e.MEMORY_PART_BYTES && len(data)<e.MEMORY_WIRE_WINDOW)
    // A cancelled replacement must leave the old generation readable.
    stop:=true
    testing.expect(t,!e.save_memory_cache(path,43,&idx,&overview,&stop))
    restored:e.Cleanup_Index
    saved:e.Memory_Overview
    if !testing.expect(t,e.load_memory_cache(path,42,&restored,&saved)) { return }
    testing.expect(t,restored.opaque_reasons[17]==string(bytes))
    testing.expect(t,raw_data(restored.opaque_reasons[17])==raw_data(restored.opaque_reasons[18]))
    testing.expect(t,19 in restored.opaque_reasons && restored.opaque_reasons[19]=="")
    testing.expect_value(t,restored.names["tail"],max(int))
    testing.expect_value(t,restored.names["negative"],min(int))
    data[len(data)-1]~=1
    testing.expect(t,os.write_entire_file(path,data)==nil)
    restored.next=123
    testing.expect(t,!e.load_memory_cache(path,42,&restored,&saved))
    testing.expect_value(t,restored.next,123)
}

@test
memory_compact_queues_preserve_full_width_roles_and_closure :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    last:=int(u64(max(u32))/e.CLEANUP_LAYERS)
    testing.expect(t,e.memory_roles_fit_u32(last))
    testing.expect(t,!e.memory_roles_fit_u32(last+1))
    testing.expect(t,!e.memory_roles_fit_u32(max(int)))
    idx:=e.Cleanup_Index{next=8193,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    for i in 1..<idx.next {
        e.cleanup_link(&idx,i,i+1,kind=.Contains if i%5==0 else .Flow)
        if i%7==0 { e.cleanup_link(&idx,i+1,i,kind=.Extract) }
    }
    e.cleanup_link(&idx,idx.next,1,kind=.Contains_Key)
    roots:=[]int{1,1,511,2048,idx.next}
    narrow:=e.memory_role_queue(u32,&idx,roots)
    wide:=e.memory_role_queue(int,&idx,roots)
    testing.expect(t,string(narrow)==string(wide))
    a:=make([]bool,idx.next+1); b:=make([]bool,idx.next+1)
    e.memory_slice_queue(u32,idx.forward,roots,a,false)
    e.memory_slice_queue(int,idx.forward,roots,b,false)
    for value,i in a { testing.expect(t,value==b[i] && value==(i!=0)) }
}

@test
memory_cache_partition_recovery :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    path:=e.memory_cache_path(test_root(t,"memory-parts"),false)
    dir:=e.cat(path,".parts")
    far:=e.MEMORY_GRAPH_GROUP_PAGES*len(e.Cleanup_Graph_Page)+5
    idx:=e.Cleanup_Index{next=far,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    e.cleanup_link(&idx,1,far,777)
    e.cleanup_link(&idx,far,1,-777,kind=.Contains,evidence=23)
    o:e.Memory_Overview
    if !testing.expect(t,e.save_memory_cache(path,11,&idx,&o)) { return }
    data,err:=os.read_entire_file(path,context.allocator)
    if !testing.expect(t,err==nil) { return }
    parts:=transmute([]e.Memory_Part)data[size_of(e.Memory_Cache_Header):]
    target:=""
    for p in parts {
        if p.section==.Forward && p.first_page==e.MEMORY_GRAPH_GROUP_PAGES {
            target=e.join_path(dir,e.memory_part_name(p))
        }
    }
    if !testing.expect(t,target!="") { return }
    restored:e.Cleanup_Index
    saved:e.Memory_Overview
    testing.expect(t,!e.load_memory_cache(path,12,&restored,&saved))
    if !testing.expect(t,e.load_memory_cache(path,11,&restored,&saved)) { return }
    forward:=e.cleanup_edges(restored.forward,far)
    backward:=e.cleanup_edges(restored.backward,far)
    if !testing.expect(t,len(forward.arcs)==1 && len(backward.arcs)==1) { return }
    testing.expect_value(t,e.cleanup_at(forward,0).evidence,23)
    testing.expect_value(t,e.cleanup_at(backward,0).call,-777)
    // The stage has already been written and synced when cancellation is
    // observed at the publication boundary. Neither file may be replaced.
    abort:=true
    for _ in 0..<8 {
        testing.expect(t,!e.memory_publish_file(path,[]u8{1,2,3},{},&abort))
        testing.expect(t,!e.memory_publish_file(target,[]u8{4,5,6},{},&abort))
        testing.expect(t,e.load_memory_cache(path,11,&restored,&saved))
    }
    // A contending writer and an interrupted result cannot replace this generation.
    identity:=e.canonical_path(path)
    if !testing.expect(t,e.memory_writer_claim(identity)) { return }
    testing.expect(t,!e.save_memory_cache(path,12,&idx,&o))
    e.memory_writer_release(identity)
    o.interrupted=true
    testing.expect(t,!e.save_memory_cache(path,12,&idx,&o))
    o.interrupted=false
    // Fail encoding after the new generation's first graph group has
    // already reached disk. The previous manifest must still be usable.
    when size_of(int)>4 {
        first:=e.cleanup_edges(idx.forward,1)
        last:=e.cleanup_edges(idx.forward,far)
        first.arcs[0].call=888
        last.arcs[0].detail.call=max(int)
        testing.expect(t,!e.save_memory_cache(path,12,&idx,&o))
        last.arcs[0].detail.call=-777
        first.arcs[0].call=777
    }
    testing.expect(t,e.load_memory_cache(path,11,&restored,&saved))
    testing.expect_value(t,e.cleanup_at(e.cleanup_edges(restored.forward,1),0).call,777)
    bytes,failure:=os.read_entire_file(target,context.allocator)
    if !testing.expect(t,failure==nil && len(bytes)>0) { return }
    bytes[0]~=1
    restored.next=99
    for damaged in ([][]u8{bytes,bytes[:len(bytes)-1]}) {
        testing.expect(t,os.write_entire_file(target,damaged)==nil)
        testing.expect(t,!e.load_memory_cache(path,11,&restored,&saved))
        testing.expect_value(t,restored.next,99)
    }
    testing.expect(t,os.remove(target)==nil)
    testing.expect(t,!e.load_memory_cache(path,11,&restored,&saved))
    // Simulate unreachable parts left by an interrupted writer.
    orphan:=e.join_path(dir,"00000000000000000000000000000000.bin")
    other:=e.join_path(dir,"keep.bin")
    for file in ([]string{target,orphan,other}) { testing.expect(t,os.write_entire_file(file,bytes)==nil) }
    testing.expect(t,e.save_memory_cache(path,12,&idx,&o))
    testing.expect(t,!os.exists(orphan) && os.exists(other))
    testing.expect(t,e.load_memory_cache(path,12,&restored,&saved))
    testing.expect_value(t,restored.next,far)
    testing.expect(t,!e.load_memory_cache(path,11,&restored,&saved))

    // A structurally plausible but misplaced graph partition is invalid
    // even if the manifest checksum has been recomputed.
    manifest,read_err:=os.read_entire_file(path,context.allocator)
    if !testing.expect(t,read_err==nil) { return }
    header:=cast(^e.Memory_Cache_Header)raw_data(manifest)
    body:=manifest[size_of(header^):]
    for &part in transmute([]e.Memory_Part)body {
        if part.section==.Backward { part.first_page+=1; break }
    }
    header.checksum=xxhash.XXH64(body,12)
    testing.expect(t,os.write_entire_file(path,manifest)==nil)
    testing.expect(t,!e.load_memory_cache(path,12,&restored,&saved))
    for &part in transmute([]e.Memory_Part)body {
        if part.section==.Backward { part.first_page-=1; break }
    }
    header.checksum=xxhash.XXH64(body,12)
    header.revision-=1
    testing.expect(t,os.write_entire_file(path,manifest)==nil)
    testing.expect(t,!e.load_memory_cache(path,12,&restored,&saved))
    // A consistent wire checksum cannot make out-of-range endpoints valid.
    idx.next=1
    testing.expect(t,e.save_memory_cache(path,13,&idx,&o))
    testing.expect(t,!e.load_memory_cache(path,13,&restored,&saved))
}

@test
memory_cache_partition_paths :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"memory-paths")
    path:=e.memory_cache_path(root,false)
    dir:=e.cat(path,".parts")
    idx:e.Cleanup_Index
    o:e.Memory_Overview
    if !testing.expect(t,e.save_memory_cache(path,1,&idx,&o)) { return }
    // An existing file is never a valid partition directory.
    testing.expect(t,os.remove_all(dir)==nil)
    testing.expect(t,os.write_entire_file(dir,[]u8{1})==nil)
    testing.expect(t,!e.load_memory_cache(path,1,&idx,&o))
    testing.expect(t,!e.save_memory_cache(path,2,&idx,&o))
    testing.expect(t,os.remove(dir)==nil)
    outside:=test_root(t,"memory-outside")
    if os.symlink(outside,dir)==nil {
        testing.expect(t,!e.load_memory_cache(path,1,&idx,&o))
        testing.expect(t,!e.save_memory_cache(path,2,&idx,&o))
        entries,err:=os.read_all_directory_by_path(outside,context.allocator)
        testing.expect(t,err==nil && len(entries)==0)
        testing.expect(t,os.remove(dir)==nil)
    }
}

@test
memory_cache_dependency_identity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.Catalog{root="one",build_defines=[]string{"MODE=true"}}
    append(&c.entries,e.Catalog_Entry{key="f"},e.Catalog_Entry{key="g"})
    append(&c.sources,e.Catalog_Source{path="dep.odin",size=12,hash=34})
    append(&c.imported_directories,"dep")
    key:=e.memory_cache_key(&c,false)
    testing.expect(t,e.memory_cache_key(&c,true)!=key)
    c.analysis_configuration+=1
    testing.expect(t,e.memory_cache_key(&c,false)!=key)
    c.analysis_configuration-=1
    c.sources[0].hash+=1
    testing.expect(t,e.memory_cache_key(&c,false)!=key)
    c.sources[0].hash-=1
    c.entries[0],c.entries[1]=c.entries[1],c.entries[0]
    testing.expect(t,e.memory_cache_key(&c,false)!=key)
    c.entries[0],c.entries[1]=c.entries[1],c.entries[0]
    testing.expect(t,e.memory_cache_key(&c,false)==key)
    c.imported_directories[0]="another"
    testing.expect(t,e.memory_cache_key(&c,false)!=key)
}

when #config(ODVISER_TEST_LARGE_CACHE,false) {
    @test
    memory_cache_beyond_snapshot_limit :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        path:=e.memory_cache_path(test_root(t,"memory-large"),false)
        bytes:=make([]u8,513*mem.Megabyte)
        for i in 0..<513 {
            bytes[i*mem.Megabyte]=u8(i%251)
            bytes[i*mem.Megabyte+1]=u8(i/251)
        }
        idx,restored:e.Cleanup_Index
        o,saved:e.Memory_Overview
        idx.opaque_reasons[1]=string(bytes)
        if !testing.expect(t,e.save_memory_cache(path,55,&idx,&o)) { return }
        files,err:=os.read_all_directory_by_path(e.cat(path,".parts"),context.allocator)
        testing.expect(t,err==nil)
        size:=i64(0)
        for file in files { size+=file.size }
        when !e.MEMORY_COMPRESS { testing.expect(t,size>512*mem.Megabyte) }
        if !testing.expect(t,e.load_memory_cache(path,55,&restored,&saved)) { return }
        testing.expect(t,restored.opaque_reasons[1]==string(bytes))
    }
}
