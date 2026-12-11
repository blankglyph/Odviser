package acceptance

import "core:mem"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"
import e "../src/engine"

when e.MEMORY_GROUPS || e.MEMORY_CONNECTED {
    @test
    memory_group_replay :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_root(t,"group")
        path:=e.memory_cache_path(root,false)
        config:=e.Config{odin_root=ODIN_ROOT}
        src :: `package fixture
Box :: struct { data: ^int, items: [dynamic]int }
global: ^int
act :: proc(b: ^Box, n: int, cb: proc(x: int) -> int) -> (p: ^int, ok: bool) {
    p = new(int)
    b.data = p
    for i in 0..<n { append(&b.items, cb(i)) }
    if n < 0 { defer free(p); return nil, false }
    p^ = twice(step(n))
    global = b.data
    return p, true
}
twice :: proc(x: int) -> int { if x==0 { return 0 }; return step(x-1) }
step :: proc(x: int) -> int { if x<=0 { return 0 }; return twice(x-1) }
init_box :: proc(n: int) -> Box { b: Box; _, _ = act(&b,n,step); return b }
last :: proc() { b:=init_box(1); free(b.data); delete(b.items) }
tail :: proc() -> int { return 42 }
`
        previous:e.Memory_Row_Image
        defer e.memory_rows_destroy(&previous)
        text:=string(src)
        for edit,i in ([][2]string{{"",""},{"42","43"},{"43","44"},{"data: ^int","data: ^int, flag: bool"},
            {"twice(step(n))","step(step(n))"},{"global: ^int","global: ^int\nother: ^int"},
            {"init_box :: proc(n: int)","init_box :: proc(n: int, more:=false)"},{"44","45"},{"45","46"},{"46","47"}}) {
            if i==8 { append(&config.defines,"GROUP_TEST=true") }
            if i>0 { text,_=strings.replace_all(text,edit[0],edit[1]) }
            testing.expect(t,os.write_entire_file(e.join_path(root,"a.odin"),transmute([]u8)text)==nil)
            c:=e.build_catalog(root,&config)
            key:=e.memory_cache_key(&c,false)
            idx:e.Cleanup_Index
            o:e.Memory_Overview
            inc:e.Memory_Increment
            testing.expect(t,!e.memory_prepare_increment(&inc,&c,false,path,key,&idx,&o))
            if i==8 { testing.expect_value(t,len(inc.prior_group.inputs),0) }
            if i==2 && e.MEMORY_CONNECTED { previous.connected.record.output[0]~=1 }
            if i==2 && len(inc.prior_group.output)>0 { inc.prior_group.output[0]~=1 }
            owned:e.Memory_Row_Image
            idx=e.build_cleanup_index(&c,increment=&inc,previous_rows=&previous,rows=&owned)
            e.memory_rows_destroy(&previous)
            previous=owned
            testing.expect(t,len(inc.current.group.output)>0)
            expected:=3 if i==1 || i==7 || i==9 else 0
            testing.expect_value(t,inc.group_checked+inc.group_hits,expected)
            when e.VERIFY_GROUPS || e.VERIFY_CONNECTED { testing.expect_value(t,inc.group_hits,0) }
            testing.expect_value(t,inc.walked+inc.replayed+inc.group_hits,6)
            o=e.memory_overview(&idx,&c)
            testing.expect(t,e.save_memory_cache(path,key,&idx,&o))
            idx.increment=nil
            e.memory_finish_increment(&inc)
            clean:=e.build_cleanup_index(&c)
            _=e.memory_overview(&clean,&c)
            testing.expect_value(t,idx.next,clean.next)
            leaf_graph_equal(t,idx.forward,clean.forward,clean.next)
            leaf_graph_equal(t,idx.backward,clean.backward,clean.next)
            testing.expect(t,reflect.equal(idx.evidence[:],clean.evidence[:],true))
            testing.expect(t,reflect.equal(idx.allocations[:],clean.allocations[:],true))
            testing.expect(t,reflect.equal(idx.releases[:],clean.releases[:],true))
            testing.expect(t,reflect.equal(idx.fields[:],clean.fields[:],true))
        }
    }
}
