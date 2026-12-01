package main

import "core:mem"
import "core:testing"
import e "../engine"
import ui "../ui"

outcome_test_allocation :: proc(a:^Editor,procedure:string) -> int {
    for item,i in a.cleanup_review.index.allocations { if a.catalog.entries[item.site.entry].name==procedure { return i } }
    return -1
}

@test
memory_outcome_table_places_each_outcome_by_caller_and_allocator :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review
    allocation:=outcome_test_allocation(a,"using_allocator")
    if !testing.expect(t,allocation>=0) { return }
    table:=memory_outcome_table_build(a,allocation)
    testing.expect(t,len(table.allocators)>=2 && len(table.callers)>=3 && table.instances>=1)
    placed:=0; kinds:bit_set[e.Memory_Allocator_Kind]
    for key,cell in table.cells {
        for ref in cell {
            x:=v.overview.allocations[ref.allocation].outcomes[ref.outcome]
            testing.expect_value(t,x.call,table.callers[key[0]])
            testing.expect_value(t,x.allocator,table.allocators[key[1]])
            testing.expect(t,v.index.allocations[ref.allocation].site.source==table.site.source)
            if x.allocator>=0 { kinds+={v.overview.allocators[x.allocator].kind} }
            placed+=1
        }
    }
    testing.expect_value(t,placed,table.outcomes)
    testing.expect(t,.Temp in kinds && .Context in kinds)
    for c,i in table.callers { if c==0 { testing.expect_value(t,i,0) } }
    // The current outcome's caller and allocator lead the table.
    last:=v.overview.allocations[allocation].outcomes[len(v.overview.allocations[allocation].outcomes)-1]
    focused:=memory_outcome_table_build(a,allocation,{allocation,len(v.overview.allocations[allocation].outcomes)-1})
    testing.expect(t,focused.callers[0]==last.call && focused.allocators[0]==last.allocator)
}

@test
memory_outcome_table_opens_an_outcome_lifecycle :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers")
    path_test_click(t,a,lifecycle_test_details,"freed   ·")
    ui.begin(&a.ui); path_test_inspector(a); ui.end(&a.ui)
    texts:=reset_test_texts(a)
    for needle in ([]string{"Outcomes at this site","Released","No release"}) { testing.expectf(t,texts[needle],"Missing %s",needle) }
    path_test_click(t,a,path_test_inspector,"No release",true)
    if !testing.expect(t,v.path_choice.valid && v.path_choice.selection.kind==.Outcome) { return }
    x:=v.overview.allocations[v.path_choice.selection.index].outcomes[v.path_choice.selection.outcome]
    testing.expect_value(t,x.fate,e.Memory_Fate.Unreleased)
    // The current outcome's row now leads the table.
    table:=memory_outcome_table_build(a,v.path_choice.selection.index,memory_outcome_table_focus(v))
    testing.expect(t,table.callers[0]==x.call && table.allocators[0]==x.allocator)
    // The details now draw that outcome's lifecycle.
    shown,ok:=memory_lifecycle_path(a)
    testing.expect(t,ok && shown.selection==v.path_choice.selection && shown.allocation==v.path_choice.selection.index)
    ui.begin(&a.ui); lifecycle_test_details(a); ui.end(&a.ui)
    texts=reset_test_texts(a)
    testing.expect(t,texts["Lifecycle"])
}
