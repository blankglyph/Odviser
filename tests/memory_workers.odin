package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_worker_admission :: proc(t:^testing.T) {
    plan :: e.memory_worker_plan
    testing.expect_value(t,plan(12,0,1,8192,256),1)
    testing.expect_value(t,plan(12,31,16,8192,96),1)
    testing.expect_value(t,plan(12,32,16,8192,96),2)
    testing.expect_value(t,plan(12,96,16,8192,96),6)
    testing.expect_value(t,plan(6,1024,1,8192,512),6)
    testing.expect_value(t,plan(12,1024,1,4096,512),4)
    testing.expect_value(t,plan(12,1024,1,2048,64),1)
    testing.expect_value(t,plan(12,1024,1,0,64),1)
    testing.expect_value(t,plan(1,max(int),1,max(int),64),1)
    testing.expect_value(t,plan(32,max(int),1,max(int),64),32)
}

@test
memory_independent_reverse_closures :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=35000,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    for i in 1..<33000 { e.cleanup_link(&idx,i,i+1) }
    e.cleanup_link(&idx,30000,15000)
    seeds:=[3][]int{{5,10,5},{20000},{0,33000,35000}}
    expected:[3][]bool
    for roots,i in seeds { expected[i]=e.memory_graph_slice(idx.backward,roots,idx.next) }
    for _ in 0..<6 {
        actual:=e.memory_allocator_slices(&idx,seeds)
        for row,i in actual { testing.expect(t,slice.equal(row,expected[i])) }
    }
    stop:=true; idx.stop=&stop
    cancelled:=e.memory_allocator_slices(&idx,seeds)
    for row in cancelled { testing.expect(t,!row[1]) }
}
