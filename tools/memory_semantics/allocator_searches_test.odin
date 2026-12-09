package memory_semantics

import "core:mem"
import "core:testing"
import e "../../src/engine"

@test
distinct_allocator_calls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:Analysis
    analyze(t,&a,"tests/fixtures/memory_allocator_searches")
    expected:map[string]e.Memory_Fate
    expected["individual"]=.Released; expected["temporary"]=.Temp
    expected["first"]=.Arena; expected["second"]=.Arena
    identities:map[int]bool
    seen:map[string]bool
    retained:=false
    for alloc,i in a.idx.allocations {
        row:=a.o.allocations[i]
        switch name(&a,alloc.site) {
        case "acquire":
            testing.expect(t,row.fate==.Mixed)
            for x in row.outcomes {
                caller:=name(&a,a.idx.call_sites[x.call])
                testing.expectf(t,caller in expected && expected[caller]==x.fate,"%s got %v",caller,x.fate)
                testing.expect(t,caller not_in seen && x.allocator>=0)
                seen[caller]=true
                if x.allocator>=0 { identities[a.o.allocators[x.allocator].identity]=true }
                testing.expect(t,x.path!=nil && x.path.outer!=nil && x.path.outer.call==x.call)
            }
        case "retained":
            retained=true
            testing.expect(t,row.fate==.Released && row.allocators=={.Context})
        }
    }
    testing.expect(t,retained)
    testing.expect_value(t,len(seen),4)
    testing.expect_value(t,len(identities),4)
    for warning in a.o.warnings { testing.expect(t,warning.kind!=.Allocator_Mismatch) }
}
