package acceptance

import "core:mem"
import "core:os"
import "core:fmt"
import "core:testing"
import e "../src/engine"

// Several unresolved parameters share the same field spelling and type
// input. Their read edges need a stable order even across fresh maps.
@test
memory_identity_field_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"field_order")
    text:=`package fixture
Box :: struct { p: ^int }
`
    for i in 0..<32 {
        text=e.cat(text,fmt.aprintf("read_%d",i)," :: proc(a: ^Box) -> ^int { return a.p }\n")
    }
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),transmute([]u8)text)==nil)
    c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
    clean:=e.build_cleanup_index(&c)
    testing.expect_value(t,len(clean.fields),32)
    for _ in 0..<8 {
        other:=e.build_cleanup_index(&c)
        testing.expect_value(t,other.next,clean.next)
        leaf_graph_equal(t,clean.forward,other.forward,clean.next)
        leaf_graph_equal(t,clean.backward,other.backward,clean.next)
    }
}

// Shift the value, proof, path and signed-call spaces independently. A row
// with a changed second supporter must detach an already translated prefix.
identity_fixture :: proc(old,out:^e.Memory_Row_Image,base,proof,path:int,change:bool)->e.Cleanup_Index {
    idx:=e.Cleanup_Index{forward={allocator=context.allocator},backward={allocator=context.allocator}}
    if out!=nil { e.memory_rows_begin(&idx,old,out,123,context.allocator) }
    idx.next=base
    resize(&idx.evidence,proof); resize(&idx.paths,path)
    owner:=e.Catalog_Entry{kind=.Procedure,key="pkg::worker",signature="worker :: proc()"}
    e.memory_rows_owner(&idx,.Body,&owner)
    idx.next+=64
    resize(&idx.evidence,proof+64); resize(&idx.paths,path+64)
    for n in 1..<31 {
        e.cleanup_link(&idx,base+n,base+n+32,base+32,path+n,.Flow,proof+n)
        e.cleanup_link(&idx,base+n,base+n+32,base+32,path+n,.Flow,proof+n)
    }
    e.memory_rows_owner(&idx,.Linker)
    if change {
        e.cleanup_link(&idx,base+1,base+44,base+32,path+1,.Flow,proof+1)
    }
    if out!=nil { e.memory_rows_freeze(&idx) }
    return idx
}

@test
memory_identity_history :: proc(t:^testing.T) {
    old:e.Memory_Row_Image
    defer e.memory_rows_destroy(&old)
    seed:=u32(912471)
    last:int
    for i in 0..<256 {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        seed=seed*1664525+1013904223
        base:=int(seed%2048)+1
        proof,path:=1+int(seed%19),1+int(seed%31)
        change:=i%3==1
        next:e.Memory_Row_Image
        idx:=identity_fixture(&old,&next,base,proof,path,change)
        if i>0 {
            prev:=old.pages[0][(last+2)/1024][(last+2)%1024]
            row:=e.cleanup_edges(idx.forward,base+2)
            testing.expect(t,raw_data(row.arcs)==raw_data(prev.arcs))
            testing.expect(t,next.shared_forward>=29 && next.shared_backward>=29)
            testing.expect(t,next.obsolete_bytes<=next.live_bytes)
        }
        e.memory_rows_destroy(&old)
        old=next; last=base
        clean:=identity_fixture(nil,nil,base,proof,path,change)
        leaf_graph_equal(t,idx.forward,clean.forward,idx.next)
        leaf_graph_equal(t,idx.backward,clean.backward,idx.next)
        testing.expect_value(t,e.cleanup_at(e.cleanup_edges(idx.backward,base+34),0).call,-base-32)
        testing.expect_value(t,e.cleanup_at(e.cleanup_edges(idx.forward,base+2),0).evidence,proof+2)
        ref,ok:=e.memory_local_ref(&old,.Evidence,proof+1)
        testing.expect(t,ok && ref.ordinal==1 && old.producers[ref.producer].key.kind==.Body)
        _,outside:=e.memory_local_ref(&old,.Evidence,proof+64)
        testing.expect(t,!outside)
    }
}

@test
memory_identity_collision :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=e.Catalog_Entry{kind=.Procedure,key="p::a",signature="a :: proc()"}
    b:=e.Catalog_Entry{kind=.Procedure,key="p::b",signature="b :: proc()"}
    old:e.Memory_Row_Image
    defer e.memory_rows_destroy(&old)
    idx:e.Cleanup_Index
    e.memory_rows_begin(&idx,nil,&old,7,context.allocator)
    e.memory_rows_owner(&idx,.Body,&a)
    idx.next=2; e.cleanup_link(&idx,1,2)
    e.memory_rows_freeze(&idx)
    for duplicate in ([]bool{false,true}) {
        c:e.Catalog
        append(&c.entries,b)
        if duplicate { append(&c.entries,b) }
        current:e.Cleanup_Index
        out:e.Memory_Row_Image
        defer e.memory_rows_destroy(&out)
        e.memory_rows_begin(&current,&old,&out,7,context.allocator,&c)
        // Inject a colliding bucket into private lookup scratch. The frozen
        // graph and exact declaration witnesses stay untouched.
        digest:=e.index_order_append(e.index_order_append(0,b.key),b.signature)
        current.row_build.producers[{.Body,digest}]=2
        e.memory_rows_owner(&current,.Body,&b)
        current.next=2; e.cleanup_link(&current,1,2)
        e.memory_rows_freeze(&current)
        testing.expect_value(t,out.shared_links,0)
        testing.expect_value(t,out.ambiguous,int(duplicate))
        testing.expect_value(t,out.rejected,1)
    }
    _,bad:=e.memory_row_delta({to=1,call=min(int)},{to=2,call=1})
    testing.expect(t,!bad)
    delta,ok:=e.memory_row_delta({to=1,call= -1,evidence=1},{to=max(int),call= -max(int),evidence=max(int)})
    testing.expect(t,ok && delta.value==max(int)-1 && delta.call==max(int)-1 && delta.evidence==max(int)-1)
}
