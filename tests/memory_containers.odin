#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

// Every named allocation, including the backing, has an independent expectation.
// A missing allocation fails this test just as an unexpected release does.
@test
memory_container_membership_and_release :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_containers"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    evidence:=e.memory_evidence_index(&idx,&o)
    Group :: struct { procedure, released, dropped, possible:string }
    groups:=[]Group{
        {"check_presence","m live","old",""},
        {"equal_keys","m first surviving","second overwritten",""},
        {"distinct_keys","m first surviving","second removed",""},
        {"runtime_keys","m fresh","old","first second"},
        {"same_source","m first","second",""},
        {"clear_map","m c d","a b",""},
        {"array_replace","a second replacement","first",""},
        {"clear_array","a saved fresh","removed",""},
        {"resize_array","a keep","removed",""},
        {"shrink_array","a keep","","tail"},
        {"shrink_capacity","a keep","",""},
        {"remove_elements","a a3 a4","a0 a1 a2",""},
        {"owner_replace","h.entries live","old",""},
        {"shrink_zero","a","","child"},
        {"produce","m first","second",""},
        {"map_shrink","m key item","",""},
        {"spread_window","a src right","left",""},
        {"update_slot","m replaced last","old",""},
        {"copied_descriptor","a live","old",""},
        {"append_spread","a src right","left",""},
        {"branch_clear","m","","old"},
        {"backing_moves","a payload","",""},
        {"shrink_borrow","a","",""},
    }
    want:=make(map[[2]string]e.Memory_Fate)
    fates:=[3]e.Memory_Fate{.Released,.Unreleased,.Possibly_Released}
    for g in groups {
        for labels,i in ([3]string{g.released,g.dropped,g.possible}) {
            for label in strings.split(labels," ") {
                if label!="" { want[{g.procedure,label}]=fates[i] }
            }
        }
    }
    for a,i in idx.allocations {
        name:=c.entries[a.site.entry].name
        key:=[2]string{name,a.site.label}
        expected,ok:=want[key]
        testing.expectf(t,ok && o.allocations[i].fate==expected,"%s.%s: got %v, expected %v (listed %t)",name,a.site.label,o.allocations[i].fate,expected,ok)
        delete_key(&want,key)
        if name=="runtime_keys" && a.site.label=="fresh" {
            trace:=e.memory_evidence(&evidence,{.Outcome,i,0})
            last:=trace.steps[len(trace.steps)-1]
            testing.expect(t,last.kind==.Release && last.site.text=="delete(val)")
        }
        if name!="equal_keys" { continue }
        trace:=e.memory_evidence(&evidence,{.Outcome,i,0})
        terminal:=trace.steps[len(trace.steps)-1]
        if expected==.Released {
            release:="delete(m)" if a.site.label=="m" else "delete(k)" if a.site.label=="first" else "delete(v)"
            testing.expectf(t,terminal.kind==.Release && terminal.site.text==release,"%s trace ended at %v %s",a.site.label,terminal.kind,terminal.site.text)
        } else {
            removed:=false
            for step in trace.steps {
                testing.expectf(t,step.kind!=.Release,"%s inherited %s",a.site.label,step.site.text)
                if step.kind==.Container_Remove {
                    testing.expect_value(t,step.site.text,"m[second]=surviving")
                    removed=true
                }
            }
            testing.expect_value(t,removed,a.site.label=="overwritten")
        }
    }
    testing.expectf(t,len(want)==0,"Missing allocations: %v",want)
    moves:=map[string]string{"backing_moves"="resize(&a,20)","shrink_borrow"="shrink(&a)"}
    for w,i in o.warnings {
        if w.kind==.Context_Result && c.entries[w.site.entry].name=="produce" { continue }
        if w.kind==.No_Release && c.entries[w.site.entry].name=="owner_replace" {
            testing.expect_value(t,w.site.text,`h.entries["x"]=old`)
            continue
        }
        if w.backing_move {
            name:=c.entries[w.site.entry].name
            want_move,ok:=moves[name]
            testing.expectf(t,ok && w.related.text==want_move && w.possible,"Unexpected move at %s %s",name,w.site.text)
            testing.expect_value(t,w.site.text,"old_view[0]" if name=="backing_moves" else "old^")
            trace:=e.memory_evidence(&evidence,{.Warning,i,0})
            if testing.expect_value(t,len(trace.steps),4) {
                testing.expect_value(t,trace.steps[0].kind,e.Memory_Evidence_Kind.Allocation)
                testing.expect_value(t,trace.steps[1].kind,e.Memory_Evidence_Kind.Backing_Borrow)
                testing.expect_value(t,trace.steps[2].kind,e.Memory_Evidence_Kind.Backing_Move)
                testing.expect_value(t,trace.steps[3].kind,e.Memory_Evidence_Kind.Use)
            }
            delete_key(&moves,name)
            continue
        }
        testing.expectf(t,w.kind==.Unreleased,"Unexpected %v at %s",w.kind,fmt.tprintf("%s %s",c.entries[w.site.entry].name,w.site.text))
    }
    testing.expectf(t,len(moves)==0,"Missing backing move warnings: %v",moves)
}
