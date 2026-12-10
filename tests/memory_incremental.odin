package acceptance

import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"

// Exercise a negative dependency: the old walk did not visit the filtered
// destination. Enabling it or adding an edge to a leaf must still invalidate.
@test
memory_incremental_frontiers :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=8,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    e.cleanup_link(&idx,1,2,10)
    e.cleanup_link(&idx,2,3,-10)
    e.cleanup_link(&idx,2,4,-11)
    relevant:=make([]bool,9)
    for &v in relevant { v=true }
    relevant[3]=false
    seeds:=[]int{e.cleanup_fact(1,1)}
    options:=e.Cleanup_Flow_Options{relevant=relevant}
    first:=e.Memory_Walk_Attempt{limit=100}
    search:=e.Cleanup_Search{index=&idx,attempt=&first}
    initial:=e.cleanup_flow(&search,idx.forward,seeds,options)
    testing.expect(t,!e.cleanup_reached_at(initial,3,1) && len(first.row.states)>0)
    replay:=e.Memory_Walk_Attempt{old=&first.row,limit=100}
    search.attempt=&replay
    again:=e.cleanup_flow(&search,idx.forward,seeds,options)
    testing.expect(t,replay.hit && len(again)==len(initial))
    relevant[3]=true
    replay={old=&first.row,limit=100}
    changed:=e.cleanup_flow(&search,idx.forward,seeds,options)
    testing.expect(t,!replay.hit && e.cleanup_reached_at(changed,3,1) && !e.cleanup_reached_at(changed,4,1))
    row:=replay.row
    e.cleanup_link(&idx,3,5)
    replay={old=&row,limit=100}
    extended:=e.cleanup_flow(&search,idx.forward,seeds,options)
    testing.expect(t,!replay.hit && e.cleanup_reached_at(extended,5,1))
    // An unrelated isolated edge permits replay.
    row=replay.row
    e.cleanup_link(&idx,6,7)
    replay={old=&row,limit=100}
    _=e.cleanup_flow(&search,idx.forward,seeds,options)
    testing.expect(t,replay.hit)
    idx.shared[2]=true
    replay={old=&row,limit=100}
    shared:=e.cleanup_flow(&search,idx.forward,seeds,options)
    testing.expect(t,!replay.hit && e.cleanup_reached_at(shared,4,1))
}

@test
memory_incremental_persistent_edits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"incremental")
    source:=e.join_path(root,"fixture.odin")
    path:=e.memory_cache_path(root,false)
    main :: "package fixture\nkeep :: proc() { q:=new(int); free(q) }\n"
    safe :: "run :: proc() { p:=new(int); free(p) }\n"
    leak :: "run :: proc() { p:=new(int); p^ = 42 }\n"
    testing.expect_value(t,len(safe),len(leak))
    for text,i in ([]string{main+safe,main+safe+"// notes\n",main+leak,"// shifted\n"+main+leak,main+safe,main+leak}) {
        testing.expect(t,os.write_entire_file(source,transmute([]u8)text)==nil)
        config:=e.Config{odin_root=ODIN_ROOT}
        if i==5 { config.compiler="different compiler" }
        c:=e.build_catalog(root,&config)
        key:=e.memory_cache_key(&c,false)
        idx:e.Cleanup_Index
        o:e.Memory_Overview
        inc:e.Memory_Increment
        defer e.memory_finish_increment(&inc)
        hit:=e.memory_prepare_increment(&inc,&c,false,path,key,&idx,&o)
        testing.expect_value(t,hit,i==1)
        if !hit {
            idx=e.build_cleanup_index(&c,increment=&inc)
            o=e.memory_overview(&idx,&c)
            testing.expect(t,e.save_memory_cache(path,key,&idx,&o))
        }
        if !testing.expect(t,len(o.allocations)==2) { return }
        testing.expect(t,o.allocations[0].fate==.Released)
        hazard:=i==2 || i==3 || i==5
        testing.expect_value(t,o.allocations[1].fate,e.Memory_Fate.Unreleased if hazard else e.Memory_Fate.Released)
        testing.expect_value(t,idx.allocations[1].site.source.line,4 if i==3 else 3)
        if i==2 || i==3 || i==4 { testing.expect(t,inc.trace_hits>0 && inc.body_hits>0) }
        if i==5 { testing.expect(t,inc.trace_hits==0 && inc.hits==0 && inc.body_hits==0) }
    }
}
