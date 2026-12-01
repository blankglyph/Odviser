package main

import "core:mem"
import "core:testing"
import e "../engine"

// Proving which allocator reached an allocation must not use up the budget for
// following the value afterwards. Each phase has its own budget, so the
// smallest budget that yields the complete path is below its total work.
@test
memory_evidence_budgets_each_phase_separately :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review
    checked:=0
    for w,i in v.overview.warnings {
        if w.kind!=.Unreleased || w.allocator<0 { continue }
        selection:=e.Memory_Evidence_Selection{.Warning,i,0}
        full:=memory_selected_path(v,{true,selection})
        if !testing.expect(t,full.stop!=.Search_Limit && len(full.steps)>0) { continue }
        // Find the smallest sufficient budget.
        low,high:=1,full.work
        for low<high {
            mid:=(low+high)/2
            if e.memory_evidence(&v.lookup,selection,mid).stop==.Search_Limit { low=mid+1 } else { high=mid }
        }
        testing.expectf(t,low<full.work,"one budget of %d covers both phases of a %d-unit witness",low,full.work)
        smallest:=e.memory_evidence(&v.lookup,selection,low)
        testing.expect_value(t,smallest.stop,full.stop)
        if testing.expect_value(t,len(smallest.steps),len(full.steps)) {
            for s,k in full.steps { testing.expect(t,smallest.steps[k]==s) }
        }
        checked+=1
    }
    testing.expect(t,checked>0)
}
