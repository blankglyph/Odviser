#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_loop_instances_and_exits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_loops"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c); query:=e.memory_evidence_index(&idx,&o)
    testing.expect(t,!o.limited && o.summarized_loops>=3)
    expected:=map[string][]e.Memory_Fate{
        "leak_each"={.Unreleased,.Unreleased,.Unreleased}, "last_only"={.Unreleased,.Unreleased,.Released},
        "balanced"={.Released,.Released,.Released}, "reset_each"={.Temp,.Temp,.Temp},
        "carry"={.Released}, "next_use"={.Released}, "zero_one"={.Released},
        "exit_order"={.Released,.Released,.Released}, "return_order"={.Released,.Released,.Released},
        "merged_exit"={.Released,.Released},
        "conditional_count"={.Released},
        // The first argument allocation precedes the append that acquires backing.
        "only_first"={.Possibly_Released,.Released,.Possibly_Released},
        "changing_bound"={.Released}, "fixed_array"={.Released,.Released},
        "late_stale"={.Possibly_Released}, "continue_stale"={.Released}, "retained_alias"={.Released,.Released},
        "unknown_count"={.Possibly_Released}, "unknown_last"={.Mixed,.Mixed,.Mixed},
        "large"={.Released,.Released,.Released}, "forever"={.Released,.Released,.Released,.Released,.Released},
    }
    seen:=make(map[string]int); ids:=make(map[int]bool)
    for a,i in idx.allocations {
        name:=c.entries[a.site.entry].name; j:=seen[name]; seen[name]=j+1
        if !testing.expectf(t,j<len(expected[name]),"Unexpected allocation %s in %s",a.site.text,name) { continue }
        testing.expectf(t,o.allocations[i].fate==expected[name][j],"%s visit %d: %v",name,j+1,o.allocations[i].fate)
        testing.expect(t,!ids[a.value]); ids[a.value]=true
        testing.expect(t,a.site.label!="unreachable" && a.site.label!="lost")
        if name=="conditional_count" { testing.expect_value(t,e.cleanup_guard_parameter(&idx,&c,a.site),"flag") }
        if name=="leak_each" || name=="last_only" || name=="reset_each" || name=="balanced" {
            visit:=idx.paths[a.site.path].iteration; testing.expect_value(t,idx.iterations[visit].number,j+1)
            path:=e.memory_evidence(&query,{kind=.Outcome,index=i})
            last:=path.steps[len(path.steps)-1]
            if name=="reset_each" {
                testing.expect(t,last.kind==.Reset && idx.paths[last.site.path].iteration==visit)
                matches:=e.memory_reset_evidence(&idx,&o,{.Allocation,i})
                testing.expect(t,len(matches.confirmed)==1 && idx.paths[idx.resets[matches.confirmed[0]].site.path].iteration==visit)
            }
            if name=="last_only" && j<2 { testing.expect(t,last.kind==.Drop && idx.iterations[idx.paths[last.site.path].iteration].number==j+2) }
        }
    }
    for name,want in expected { testing.expectf(t,seen[name]==len(want),"%s got %d allocation instances",name,seen[name]) }
    stale,leaks,maybe,late,continued,merged:=0,0,0,0,0,0
    for w,wi in o.warnings {
        name:=c.entries[w.site.entry].name
        switch name {
        case "next_use":
            stale+=1
            testing.expect(t,w.kind==.Use_After_Free && !w.possible)
            testing.expect(t,idx.iterations[idx.paths[w.site.path].iteration].number==2 && idx.iterations[idx.paths[w.related.path].iteration].number==1)
        case "leak_each","last_only": testing.expect(t,w.kind==.Unreleased && !w.possible); leaks+=1
        case "merged_exit": testing.expect(t,w.kind==.Use_After_Free && w.possible); merged+=1
        case "continue_stale": testing.expect(t,w.kind==.Use_After_Free && !w.possible); continued+=1
        case "late_stale":
            testing.expect(t,w.possible && w.prior_iteration); late+=1
            path:=e.memory_evidence(&query,{kind=.Warning,index=wi}); back:=-1
            for step,j in path.steps { if step.kind==.Loop_Back { back=j } }
            testing.expect(t,back>0 && back+1<len(path.steps) && path.steps[back-1].kind==.Release)
        case "unknown_count","unknown_last": testing.expect(t,w.possible); maybe+=1
        case: testing.expectf(t,false,"Unexpected %v in %s",w.kind,name)
        }
    }
    testing.expect(t,stale==1 && leaks==5 && maybe>=4 && late>=2 && continued==1 && merged==1)
    returned:[dynamic]string
    for r in idx.releases { if c.entries[r.site.entry].name=="return_order" { append(&returned,r.site.label) } }
    testing.expect(t,len(returned)==3 && returned[0]=="inside" && returned[1]=="inside" && returned[2]=="outside")
}
