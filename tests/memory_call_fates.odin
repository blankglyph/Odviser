#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
memory_fates_follow_the_allocator_and_the_receiving_call :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_call_fates"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    testing.expect(t,!o.limited)
    want:=map[string]e.Memory_Fate{
        "two_callers freed Context"=.Released,"two_callers leaked Context"=.Unreleased,
        "nested owned Context"=.Released,"nested dropped Context"=.Unreleased,
        "two_allocators scratch Temp"=.Temp,"two_allocators heap Context"=.Unreleased,
        "save_results h.data Temp"=.Temp,"save_results h.data Context"=.Stored,
        "save_results owned Arena"=.Released,
        "two_free_modes release_locally Temp"=.Temp,"two_free_modes release_locally Context"=.Released,
        "use_pair owned Context"=.Released,"use_pair dropped Context"=.Unreleased,
        "ambiguous p Temp"=.Temp,"ambiguous p Context"=.Unreleased,
        "record_callers owned Context"=.Released,"record_callers dropped Context"=.Unreleased,
    }
    for a,i in o.allocations {
        testing.expect_value(t,a.fate,e.Memory_Fate.Mixed)
        for x in a.outcomes {
            site:=e.memory_outcome_site(&idx,i,x)
            key:=fmt.aprintf("%s %s %v",c.entries[site.entry].name,site.label,o.allocators[x.allocator].kind)
            fate,ok:=want[key]; testing.expectf(t,ok && x.fate==fate,"%s was %v",key,x.fate)
            delete_key(&want,key)
        }
    }
    testing.expect_value(t,len(want),0)
    drops:=map[string]bool{"two_callers leaked"=false,"two_allocators heap"=false,"nested dropped"=false,
        "use_pair dropped"=false,"ambiguous p"=true,"record_callers dropped"=false}
    temp_warn,owner_warn:=false,false
    for w in o.warnings {
        #partial switch w.kind {
        case .Unreleased:
            key:=fmt.aprintf("%s %s",c.entries[w.site.entry].name,w.site.label)
            uncertain,ok:=drops[key]
            testing.expectf(t,ok && uncertain==w.possible,"%s possible=%v",key,w.possible)
            testing.expect(t,w.has_related && w.related.source==idx.allocations[w.allocation].site.source)
            delete_key(&drops,key)
        case .Temp_Escape: temp_warn=strings.contains(w.site.text,"context.temp_allocator")
        case .No_Release: owner_warn=strings.contains(w.site.text,"(context.allocator)")
        }
    }
    testing.expect_value(t,len(drops),0); testing.expect(t,temp_warn && owner_warn)
    if testing.expect_value(t,len(o.owners),1) {
        h:=o.owners[0]; testing.expect(t,h.status==.Temp_Escape && h.context_status==.No_Release)
        testing.expect_value(t,len(h.releases),1)
        if testing.expect_value(t,len(h.unreleased_stores),1) {
            testing.expect(t,strings.contains(idx.stores[h.unreleased_stores[0]].site.text,"(context.allocator)"))
        }
    }
}
