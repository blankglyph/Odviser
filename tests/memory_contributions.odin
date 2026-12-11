package acceptance

import "core:fmt"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:testing"
import e "../src/engine"

// No cache writes. Retire each catalog before the next attachment and
// leave no serialized graph or portable leaf available to replay.
@test
memory_contribution_history :: proc(t:^testing.T) {
    when !e.MEMORY_CONTRIBUTIONS || !e.MEMORY_LEAVES || e.VERIFY_LEAVES || e.MEMORY_GROUPS { return }
    outer:mem.Dynamic_Arena
    mem.dynamic_arena_init(&outer); defer mem.dynamic_arena_destroy(&outer)
    context.allocator=mem.dynamic_arena_allocator(&outer)
    root:=test_root(t,"contributions")
    path:=e.memory_cache_path(root,false)
    source:=e.join_path(root,"main.odin")
    one :: "first :: proc() { p:=new(int); free(p) }\n"
    edited :: "first :: proc() { p:=new(int); p^=123 }\n"
    stable :: "stable :: proc(n:int) -> int { p:=new(int); defer free(p); p^=n; return p^ }\n"
    alias :: "aliasing :: proc() -> ^int { p:=new(int); q:=p; return q }\n"
    caller :: "caller :: proc() { free(aliasing()) }\n"
    shadow :: "free :: proc(p:^int) { _=p }\n"
    prior:e.Memory_Row_Image
    defer e.memory_rows_destroy(&prior)
    for part,i in ([]string{
        one+stable+alias,edited+stable+alias,one+stable+alias,
        caller+one+stable+alias,one+stable+alias,stable+alias,alias+stable,
        one+stable+alias+shadow,one+stable+alias,edited+stable+alias,
    }) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        text:=e.cat("package fixture\n",part)
        testing.expect(t,os.write_entire_file(source,transmute([]u8)text)==nil)
        c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
        inc:e.Memory_Increment
        defer e.memory_finish_increment(&inc)
        idx:e.Cleanup_Index
        o:e.Memory_Overview
        testing.expect(t,!e.memory_prepare_increment(&inc,&c,false,path,e.memory_cache_key(&c,false),&idx,&o))
        // Simulate an exhausted disk leaf allowance. Resident admission
        // neither depends on it nor increases the persistent budget.
        inc.leaf_bytes=e.LEAF_SPACE
        current:e.Memory_Row_Image
        idx=e.build_cleanup_index(&c,increment=&inc,previous_rows=&prior,rows=&current)
        testing.expect(t,current.frozen && len(inc.current.leaves)==0)
        if i==1 || i==2 || i==9 {
            testing.expect_value(t,current.attached,2)
            testing.expect(t,current.attached_edges>=2 && current.attached_rows>=4)
            testing.expect_value(t,current.external_shared,6)
            testing.expect_value(t,inc.walked,1)
            for p in current.producers {
                if p.partition==nil { continue }
                for old in prior.producers {
                    if old.identity==p.identity && old.key==p.key {
                        testing.expect(t,old.partition.record==p.partition.record)
                    }
                }
            }
        }
        if i==1 {
            // Cancel a private generation after it pins a contribution,
            // before the graph can be frozen. Neither surviving image
            // may lose its reference or depend on the canceled arena.
            for p in current.producers {
                if p.partition==nil { continue }
                record:=p.partition.record
                refs:=record.refs
                stop:=false
                aborted:e.Memory_Row_Image
                builder:=e.Cleanup_Index{stop=&stop}
                e.memory_rows_begin(&builder,&current,&aborted,current.configuration,context.allocator)
                part:=p.partition
                base:=e.Memory_Leaf_Capture{start=part.start,proof=part.proof,result=part.result,params=part.params}
                e.memory_partition_bind(builder.row_build,&base,record)
                testing.expect_value(t,record.refs,refs+1)
                builder.next=2
                e.cleanup_link(&builder,1,2)
                stop=true
                e.memory_rows_freeze(&builder)
                testing.expect(t,!aborted.frozen)
                e.memory_rows_destroy(&aborted)
                testing.expect_value(t,record.refs,refs)
                break
            }
        }
        if i==3 { testing.expect_value(t,current.external_shared,0) }
        if i==7 { testing.expect_value(t,current.attached,0) }
        e.memory_rows_destroy(&prior)
        prior=current
        clean:=e.build_cleanup_index(&c)
        testing.expect_value(t,idx.next,clean.next)
        leaf_graph_equal(t,idx.forward,clean.forward,clean.next)
        leaf_graph_equal(t,idx.backward,clean.backward,clean.next)
        testing.expect(t,reflect.equal(idx.evidence[:],clean.evidence[:],true))
        testing.expect(t,reflect.equal(idx.allocations[:],clean.allocations[:],true))
        testing.expect(t,reflect.equal(idx.releases[:],clean.releases[:],true))
        testing.expect(t,reflect.equal(idx.reads[:],clean.reads[:],true))
    }
}

// Unordered descriptor emission used to change row order even in a clean
// index. Check both invocation and address order with several map seeds.
@test
memory_descriptor_contribution_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for trial in 0..<8 {
        idx:=e.Cleanup_Index{next=100,forward={allocator=context.allocator},backward={allocator=context.allocator}}
        b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator,
            descriptor_calls=make(map[[2]int]e.Cleanup_Descriptor_Call),descriptor_unchanged=make(map[int]int)}
        for i in 0..<32 {
            j:=(i*13+trial)%32
            b.descriptor_calls[{j/2+1,j%2+1}]={before=1,after=40+j}
        }
        e.cleanup_finish_descriptor_calls(&b)
        row:=e.cleanup_edges(idx.forward,1)
        testing.expect_value(t,len(row.arcs),32)
        for arc,i in row.arcs { testing.expect_value(t,e.cleanup_bound(row,arc).to,40+i) }
    }
}

@test
memory_result_contribution_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"return_slots")
    text:=`package fixture
Box :: struct { p: ^int }
fresh :: proc() -> ^Box { b:=new(Box); b.p=new(int); return b }
`
    for i in 0..<24 {
        text=e.cat(text,fmt.aprintf("read_%d",i)," :: proc() -> ^int { p:=fresh(); return p.p }\n")
    }
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),transmute([]u8)text)==nil)
    c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
    a:=e.build_cleanup_index(&c)
    testing.expect(t,len(a.fields)>=25)
    for _ in 0..<5 {
        b:=e.build_cleanup_index(&c)
        testing.expect_value(t,b.next,a.next)
        testing.expect_value(t,len(a.names),len(b.names))
        for key,id in a.names { testing.expect_value(t,b.names[key],id) }
        leaf_graph_equal(t,a.forward,b.forward,a.next)
        leaf_graph_equal(t,a.backward,b.backward,a.next)
    }
}
