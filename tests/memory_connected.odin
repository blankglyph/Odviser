package acceptance

import "core:mem"
import "core:os"
import "core:reflect"
import "core:testing"
import e "../src/engine"

when e.MEMORY_CONNECTED {
    // The first and last callers support the same callee. 'other' alternates
    // between having one caller and requiring external context seeds. Drop
    // every old catalog and keep the first reader pinned across replacements.
    @test
    memory_connected_supports :: proc(t:^testing.T) {
        outer:mem.Dynamic_Arena
        mem.dynamic_arena_init(&outer); defer mem.dynamic_arena_destroy(&outer)
        context.allocator=mem.dynamic_arena_allocator(&outer)
        root:=test_root(t,"connected")
        path:=e.memory_cache_path(root,false)
        file:=e.join_path(root,"main.odin")
        prefix :: `package fixture
first :: proc(p: ^int) -> ^int { return relay(p) }
relay :: proc(p: ^int) -> ^int { if p!=nil { return p }; return nil }
other :: proc(p: ^int) -> ^int { return p }
spare :: proc(n: int) -> int { return n+1 }
shared :: proc(p: ^int) -> ^int { return relay(p) }
last :: proc() { p:=new(int); `
        changes := []string{"free(relay(p))", "free(other(p))", "_ = other(p)  ", "_ = relay(p)  ", "free(relay(p))"}
        pinned,prior:e.Memory_Row_Image
        defer e.memory_rows_destroy(&pinned)
        defer e.memory_rows_destroy(&prior)
        seeds:=0
        // First keep the declaration extent fixed to isolate changes in
        // support. Then move its end and require a fresh checkpoint.
        for i in 0..<22 {
            arena:mem.Dynamic_Arena
            mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
            context.allocator=mem.dynamic_arena_allocator(&arena)
            end:=" }\n" if i<20 else "     }\n"
            text:=e.cat(prefix,changes[i%len(changes)],end)
            testing.expect(t,os.write_entire_file(file,transmute([]u8)text)==nil)
            config:=e.Config{odin_root=ODIN_ROOT}
            c:=e.build_catalog(root,&config)
            idx:e.Cleanup_Index
            o:e.Memory_Overview
            inc:e.Memory_Increment
            defer e.memory_finish_increment(&inc)
            testing.expect(t,!e.memory_prepare_increment(&inc,&c,false,path,e.memory_cache_key(&c,false),&idx,&o))
            next:e.Memory_Row_Image
            old:=&pinned if i==1 else &prior
            idx=e.build_cleanup_index(&c,increment=&inc,previous_rows=old,rows=&next)
            testing.expect(t,next.frozen && next.connected!=nil)
            if i==20 {
                testing.expect_value(t,inc.group_hits+inc.group_checked,0)
                testing.expect(t,next.connected!=pinned.connected)
            } else if i>0 {
                testing.expect_value(t,inc.group_hits+inc.group_checked,3)
                when !e.VERIFY_CONNECTED {
                    testing.expect(t,next.connected==old.connected && next.attached_edges>0)
                    testing.expect_value(t,inc.walked+inc.replayed,3)
                }
            }
            seeds+=next.external_shared
            e.memory_rows_destroy(&prior)
            if i==0 { pinned=next } else { prior=next }
            fresh:=e.build_catalog(root,&config)
            clean:=e.build_cleanup_index(&fresh)
            testing.expect_value(t,idx.next,clean.next)
            leaf_graph_equal(t,idx.forward,clean.forward,clean.next)
            leaf_graph_equal(t,idx.backward,clean.backward,clean.next)
            testing.expect(t,reflect.equal(idx.evidence[:],clean.evidence[:],true))
            testing.expect(t,reflect.equal(idx.releases[:],clean.releases[:],true))
            testing.expect_value(t,len(idx.releases),1 if i%5<2 || i%5==4 else 0)
        }
        testing.expect(t,seeds>0)
    }
}
