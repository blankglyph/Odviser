package acceptance

import "core:mem"
import "core:os"
import "core:reflect"
import "core:testing"
import e "../src/engine"

// Compare the graph itself, including ordering and duplicates. View-level
// comparisons alone could miss an edge with no current allocation consumer.
leaf_graph_equal :: proc(t:^testing.T,a,b:e.Cleanup_Graph,n:int) {
    for v in 0..=n {
        x,y:=e.cleanup_edges(a,v),e.cleanup_edges(b,v)
        if !testing.expect_value(t,len(x.arcs),len(y.arcs)) { return }
        for arc,i in x.arcs { testing.expect_value(t,e.cleanup_bound(x,arc),e.cleanup_at(y,i)) }
    }
}

@test
memory_leaf_relocation :: proc(t:^testing.T) {
    leaf_relocation_case(t,"")
    leaf_relocation_case(t,"combine :: proc(a,b,c: int) -> int { p:=new(int); defer free(p); p^=a+b; return p^*c }\n")
    leaf_relocation_case(t,"pick :: proc(unused: int, value: ^int, last: int) -> ^int { return value }\n")
}

leaf_relocation_case :: proc(t:^testing.T,multi:string) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"leaf")
    path:=e.memory_cache_path(root,false)
    config:=e.Config{odin_root=ODIN_ROOT}
    header :: "package fixture\n"
    early :: "before :: proc() { a:=new(int); free(a) }\n"
    leaf :: "work :: proc(n: int) -> int { p:=new(int); defer free(p); p^=n;\n p^=(p^ * 31) ~ 123; return p^ }\n"
    give :: "give :: proc() -> ^int { p:=new(int); return p }\n"
    pass :: "pass :: proc(p: ^int) -> ^int { return p }\n"
    drop :: "drop :: proc(p: ^int) { free(p) }\n"
    late :: "last :: proc() { p:=new(int); p^=42 }\n"
    complex :: "use :: proc(b: bool) { p:=pass(give()); if b { drop(p) } else { use(true) } }\n"
    previous:e.Memory_Row_Image
    defer e.memory_rows_destroy(&previous)
    for files,i in ([][2]string{
        {header+leaf+give+pass+drop,header+complex+late},
        {header+early+drop+pass+give,header+complex+late+"    "+leaf},
        {header+give+drop+leaf+pass,header+complex},
        {header+give+drop+leaf+pass,header+complex+late},
        {header+give+drop+leaf+pass,header+complex+"free :: proc(p: ^int) {}\n"},
    }) {
        files:=files
        // The same three formals move across declaration and file boundaries.
        files[i%2]=e.cat(files[i%2],multi)
        for file,j in ([]string{"a.odin","z.odin"}) {
            testing.expect(t,os.write_entire_file(e.join_path(root,file),transmute([]u8)files[j])==nil)
        }
        c:=e.build_catalog(root,&config)
        key:=e.memory_cache_key(&c,false)
        idx:e.Cleanup_Index
        o:e.Memory_Overview
        inc:e.Memory_Increment
        testing.expect(t,!e.memory_prepare_increment(&inc,&c,false,path,key,&idx,&o))
        // Simulate an invalid local reference after decoding. A partial
        // replay followed by a walk would duplicate earlier contributions.
        damage :: proc(inc:^e.Memory_Increment) {
            for &record in inc.old_leaves {
                if len(record.dereferences)>0 {
                    record.dereferences[0][5]=max(u16)
                    return
                }
            }
        }
        if i==3 { damage(&inc) }
        owned:e.Memory_Row_Image
        idx=e.build_cleanup_index(&c,increment=&inc,previous_rows=&previous,rows=&owned)
        // Inserting declarations shifts even unchanged dense endpoints.
        // A candidate identity alone must never count as physical reuse.
        if i>0 { testing.expect(t,owned.shared_values>0) }
        e.memory_rows_destroy(&previous)
        previous=owned
        when e.MEMORY_LEAVES || e.VERIFY_LEAVES {
            hits,records:=[5]int{0,5,4,3,0},[5]int{5,6,4,5,0}
            if multi!="" && i<4 {
                records[i]+=1
                if i>0 { hits[i]+=1 }
            }
            expected:=hits[i]
            when e.MEMORY_CONTRIBUTIONS && !e.VERIFY_LEAVES && !e.MEMORY_GROUPS {
                if i==3 {
                    // The resident recipe is independent of the corrupt
                    // decoded copy. Keep the original rejection assertion
                    // on a second run that has only the disk record.
                    disk:e.Memory_Increment
                    defer e.memory_finish_increment(&disk)
                    fallback:e.Cleanup_Index
                    unused:e.Memory_Overview
                    testing.expect(t,!e.memory_prepare_increment(&disk,&c,false,path,key,&fallback,&unused))
                    damage(&disk)
                    fallback=e.build_cleanup_index(&c,increment=&disk)
                    testing.expect_value(t,disk.replayed,expected)
                    testing.expect_value(t,disk.walked+disk.replayed,len(disk.current.bodies))
                    leaf_graph_equal(t,idx.forward,fallback.forward,idx.next)
                    leaf_graph_equal(t,idx.backward,fallback.backward,idx.next)
                    testing.expect(t,owned.attached>0)
                    expected+=1
                }
            }
            testing.expect_value(t,inc.replayed+inc.verified,expected)
            testing.expect_value(t,inc.walked+inc.replayed,len(inc.current.bodies))
            testing.expect_value(t,len(inc.current.leaves),records[i])
            when e.VERIFY_LEAVES { testing.expect_value(t,inc.replayed,0) }
        }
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
        testing.expect(t,reflect.equal(idx.local_bindings[:],clean.local_bindings[:],true))
        testing.expect(t,reflect.equal(idx.reads[:],clean.reads[:],true))
        testing.expect(t,reflect.equal(idx.dereferences[:],clean.dereferences[:],true))
        testing.expect(t,reflect.equal(idx.reference_accesses[:],clean.reference_accesses[:],true))
        testing.expect(t,reflect.equal(idx.allocations[:],clean.allocations[:],true))
        testing.expect(t,reflect.equal(idx.releases[:],clean.releases[:],true))
        testing.expect(t,reflect.equal(idx.context_events[:],clean.context_events[:],true))
        testing.expect_value(t,len(idx.invalidation_snapshots),len(clean.invalidation_snapshots))
        for k,rows in clean.invalidation_snapshots { testing.expect(t,reflect.equal(rows,idx.invalidation_snapshots[k],true)) }
        testing.expect_value(t,len(idx.borrow_returns),len(clean.borrow_returns))
        for k,rows in clean.borrow_returns { testing.expect(t,reflect.equal(rows[:],idx.borrow_returns[k][:],true)) }
    }
}
