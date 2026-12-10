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
    bytes:=make([]u8,2*e.MEMORY_WIRE_WINDOW+13)
    for &b,i in bytes { b=u8(i%251) }
    idx.opaque_reasons[17]=string(bytes)
    idx.opaque_reasons[18]=string(bytes)
    idx.opaque_reasons[19]=""
    idx.names["tail"]=max(int)
    idx.names["negative"]=min(int)
    if !testing.expect(t,e.save_memory_cache(path,42,&idx,&overview)) { return }
    data,err:=os.read_entire_file(path,context.allocator)
    if !testing.expect(t,err==nil && len(data)>2*e.MEMORY_WIRE_WINDOW) { return }
    header:e.Memory_Cache_Header
    copy(mem.ptr_to_bytes(&header),data)
    testing.expect_value(t,header.checksum,xxhash.XXH64(data[size_of(header):]))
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
