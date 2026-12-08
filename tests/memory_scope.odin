package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

// A wide scope prunes its search for outside values. The pruned search must
// find the same allocations as the direct one.
@test
memory_scope_pruned_inputs_match_the_direct_search :: proc(t:^testing.T) {
    for fixture in ([]string{"memory_scope","memory_order","memory_async","memory_owned","memory_boundaries"}) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=e.join_path(e.absolute_path("tests/fixtures"),fixture)
        c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
        idx:=e.build_cleanup_index(&c); g:=e.memory_scope_graph(&idx)
        scopes:[dynamic]e.Memory_Scope
        for entry in g.procedures {
            append(&scopes,e.Memory_Scope{kind=.Entry,entry=entry},e.Memory_Scope{kind=.Package,entry=entry,package_path=c.entries[entry].package_path})
            calls:=g.calls[entry]
            for call in calls { append(&scopes,e.Memory_Scope{kind=.Subtree,call=call}) }
        }
        entering:=0
        for scope in scopes {
            r:=e.memory_reach(&idx,&c,&g,scope); limited:=false
            direct:=e.memory_scope_inputs(&r,&idx,&limited)
            pruned:=e.memory_scope_inputs(&r,&idx,&limited,direct_limit=0)
            testing.expect(t,!limited)
            for a in idx.allocations {
                if r.entries[a.site.entry] { continue }
                found:=e.cleanup_reached_at(direct,a.value,1)
                if found { entering+=1 }
                testing.expectf(t,e.cleanup_reached_at(pruned,a.value,1)==found,"%s %v: %s",fixture,scope,a.site.text)
            }
        }
        testing.expectf(t,entering>0,"%s has no value entering a scope",fixture)
    }
}
