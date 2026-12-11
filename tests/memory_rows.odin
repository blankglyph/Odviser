package acceptance

import "core:mem"
import "core:os"
import "core:reflect"
import "core:testing"
import e "../src/engine"

// Two independent producers support an identical relationship. Remove
// one, then both, then change the evidence without changing the endpoints.
row_fixture :: proc(old,out:^e.Memory_Row_Image,supports,proof:int,batched:bool)->e.Cleanup_Index {
    idx:=e.Cleanup_Index{forward={allocator=context.allocator},backward={allocator=context.allocator}}
    if out!=nil { e.memory_rows_begin(&idx,old,out,123,context.allocator) }
    idx.next=40
    for v in 1..<25 { e.cleanup_link(&idx,v,v+1,call=v,path=2,evidence=v) }
    e.memory_rows_owner(&idx,.Initializer)
    if supports>0 { e.cleanup_link(&idx,30,31,evidence=proof) }
    e.memory_rows_owner(&idx,.Body)
    if supports>1 { e.cleanup_link(&idx,30,31,evidence=proof) }
    e.memory_rows_owner(&idx,.Linker)
    if batched { idx.batch=new(e.Cleanup_Edge_Batch) }
    e.cleanup_link(&idx,32,33,call=7,evidence=proof)
    e.cleanup_link(&idx,32,34,call= -7,path=proof)
    if batched { e.cleanup_flush_edges(&idx); idx.batch=nil }
    if out!=nil { e.memory_rows_freeze(&idx) }
    return idx
}

@test
memory_row_supports :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    old:e.Memory_Row_Image
    defer e.memory_rows_destroy(&old)
    previous:e.Cleanup_Index
    for n,i in ([]int{2,1,0,1,2,2,1,0,2,2}) {
        proof:=1 if i<5 else 2
        next:e.Memory_Row_Image
        idx:=row_fixture(&old,&next,n,proof,true)
        if i>0 {
            testing.expect(t,next.shared_forward>=24 && next.shared_backward>=24 && next.shared_links>=24)
            for pair in ([2][2]e.Cleanup_Graph{{idx.forward,previous.forward},{idx.backward,previous.backward}}) {
                testing.expect(t,raw_data(e.cleanup_edges(pair[0],12).arcs)==raw_data(e.cleanup_edges(pair[1],12).arcs))
            }
            // The preceding generation is still readable, including the
            // deleted suffix and original evidence on the changed row.
            testing.expect_value(t,len(e.cleanup_edges(previous.forward,30).arcs),old.links-26)
            if i==5 { testing.expect_value(t,e.cleanup_at(e.cleanup_edges(previous.forward,30),0).evidence,1) }
        }
        e.memory_rows_destroy(&old)
        old=next
        previous=idx
        clean:=row_fixture(nil,nil,n,proof,false)
        testing.expect_value(t,len(e.cleanup_edges(idx.forward,30).arcs),n)
        testing.expect_value(t,len(e.cleanup_edges(idx.backward,31).arcs),n)
        leaf_graph_equal(t,idx.forward,clean.forward,40)
        leaf_graph_equal(t,idx.backward,clean.backward,40)
        testing.expect(t,next.obsolete_bytes<=next.live_bytes)
    }
}

@test
memory_row_aliases_and_context :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"rows")
    path:=e.memory_cache_path(root,false)
    source:=e.join_path(root,"main.odin")
    header :: "package fixture\n"
    aliases :: "share :: proc() -> ^int { p:=new(int); q:=p; return q }\n"
    implicit :: "temporary :: proc() -> ^int { return new(int, context.temp_allocator) }\n"
    twice :: "twice :: proc() { p:=new(int); defer free(p); free(p) }\n"
    client :: "client :: proc(flag: bool) { p:=share(); if flag { free(p) } }\n"
    old:e.Memory_Row_Image
    defer e.memory_rows_destroy(&old)
    for change,i in ([]string{"", "prefix :: proc() { p:=new(int); q:=p; q^=1 }\n", ""}) {
        text:=e.cat(header,change,aliases+implicit+twice+client)
        testing.expect(t,os.write_entire_file(source,transmute([]u8)text)==nil)
        c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
        key:=e.memory_cache_key(&c,false)
        idx:e.Cleanup_Index
        overview:e.Memory_Overview
        inc:e.Memory_Increment
        testing.expect(t,!e.memory_prepare_increment(&inc,&c,false,path,key,&idx,&overview))
        next:e.Memory_Row_Image
        idx=e.build_cleanup_index(&c,increment=&inc,previous_rows=&old,rows=&next)
        e.memory_rows_destroy(&old)
        old=next
        when e.MEMORY_LEAVES || e.VERIFY_LEAVES {
            if i!=0 { testing.expect_value(t,inc.replayed+inc.verified,3) }
        }
        overview=e.memory_overview(&idx,&c)
        testing.expect(t,e.save_memory_cache(path,key,&idx,&overview))
        restored:e.Cleanup_Index
        cached:e.Memory_Overview
        testing.expect(t,e.load_memory_cache(path,key,&restored,&cached))
        leaf_graph_equal(t,idx.forward,restored.forward,idx.next)
        leaf_graph_equal(t,idx.backward,restored.backward,idx.next)
        idx.increment=nil
        e.memory_finish_increment(&inc)
        clean:=e.build_cleanup_index(&c)
        _=e.memory_overview(&clean,&c)
        leaf_graph_equal(t,idx.forward,clean.forward,clean.next)
        leaf_graph_equal(t,idx.backward,clean.backward,clean.next)
        testing.expect(t,reflect.equal(idx.context_events[:],clean.context_events[:],true))
        testing.expect(t,reflect.equal(idx.backing_borrows[:],clean.backing_borrows[:],true))
        testing.expect(t,reflect.equal(idx.borrow_uses[:],clean.borrow_uses[:],true))
        testing.expect(t,reflect.equal(idx.releases[:],clean.releases[:],true))
        testing.expect_value(t,len(idx.invalidation_snapshots),len(clean.invalidation_snapshots))
        for k,rows in clean.invalidation_snapshots { testing.expect(t,reflect.equal(rows,idx.invalidation_snapshots[k],true)) }
        for k,rows in clean.borrow_returns { testing.expect(t,reflect.equal(rows[:],idx.borrow_returns[k][:],true)) }
    }
}

@test
memory_row_cancel_and_replace :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    prior:e.Memory_Row_Image
    defer e.memory_rows_destroy(&prior)
    published:=row_fixture(nil,&prior,2,1,false)
    before:=e.cleanup_edges(published.forward,30)
    // Stop after prefix adoption but before slab publication. A later
    // generation must be able to adopt the exact same published buffers.
    for changed in ([]bool{false,true}) {
        stop:=false
        idx:=e.Cleanup_Index{stop=&stop}
        partial:e.Memory_Row_Image
        e.memory_rows_begin(&idx,&prior,&partial,456 if changed else 123,context.allocator)
        idx.next=40
        e.cleanup_link(&idx,30,31,evidence=1)
        testing.expect_value(t,partial.shared_links,0 if changed else 1)
        stop=true
        e.memory_rows_freeze(&idx)
        testing.expect(t,!partial.frozen && len(idx.forward.pages)==0 && len(idx.backward.pages)==0)
        e.memory_rows_destroy(&partial)
        testing.expect_value(t,len(e.cleanup_edges(published.forward,30).arcs),2)
        testing.expect_value(t,e.cleanup_at(before,0).evidence,1)
    }
    final:e.Memory_Row_Image
    defer e.memory_rows_destroy(&final)
    latest:=row_fixture(&prior,&final,2,1,false)
    testing.expect(t,raw_data(e.cleanup_edges(latest.forward,30).arcs)==raw_data(before.arcs))
    testing.expect_value(t,final.obsolete_bytes,0)
}

@(test)
open_receiver_inputs_are_transitive :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=20,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator,call_operands=make(map[[3]int]int)}
    // A concrete receiver reaches two wrappers, a cycle and a join.
    // Independent empty cycles and single-input values must stay closed.
    for pair,i in ([][2]int{{3,4},{4,5},{5,4},{3,5},{6,7},{8,9},{9,8}}) {
        b.call_operands[{i+1,pair[0],pair[1]}]=1
    }
    e.cleanup_link(&idx,6,5)
    e.cleanup_link(&idx,3,5)
    e.cleanup_link(&idx,10,3)
    points:=make(map[int][dynamic]int)
    points[3]=make([dynamic]int,1)
    formal:=make(map[int]bool)
    for id in ([]int{3,4,5,6,8,9}) { formal[id]=true }
    joins:=make(map[int]bool)
    joins[3]=true; joins[5]=true
    inputs:=e.cleanup_open_inputs(&b,formal,joins,points)
    testing.expect_value(t,len(inputs),4)
    for id,i in inputs { testing.expect_value(t,id,i+4) }
}
