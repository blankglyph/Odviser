package memory_semantics

import "core:mem"
import "core:testing"
import e "../../src/engine"
import f "../../tests/fixtures/memory_repairs"

@test
guard_address_and_element_controls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:Analysis
    analyze(t,&a,"tests/fixtures/memory_repairs")
    for alloc,i in a.idx.allocations {
        if name(&a,alloc.site)=="unknown_offset" {
            path:=e.memory_evidence(&a.lookup,{.Outcome,i,0})
            testing.expect(t,.Address in path.release_reasons)
        }
    }
    for w in a.o.warnings {
        if w.kind==.Double_Free && name(&a,w.site)=="keyed" {
            testing.expect(t,w.site.source.line==w.related.source.line && w.site.source.offset>w.related.source.offset)
            check_site(t,&a,w.related,"keyed","free(a[1])")
            check_site(t,&a,w.site,"keyed","free(a[1])")
        }
    }
    check_cases(t,&a,[]Case{
        {"reverse","Possibly_Released",""},
        {"nested","Possibly_Released",""},
        {"complementary","Released",""},
        {"same_operand","Released",""},
        {"born_selected","Released",""},
        {"selected","Released",""},
        {"skipped","Unreleased","Unreleased"},
        {"returned_yes","Released",""},
        {"returned_no","Unreleased","Unreleased"},
        {"returned_maybe","Possibly_Released",""},
        {"statement_choice","Possibly_Released",""},
        {"mixed_view","Possibly_Released",""},
        {"via_return","Unreleased","Unreleased"},
        {"via_base","Released",""},
        {"via_argument","Unreleased","Unreleased"},
        {"shifted_alias","Unreleased","Unreleased"},
        {"unknown_offset","Possibly_Released",""},
        {"zero_offset","Released",""},
        {"short_prefix","Released",""},
        {"shift_then_free","Released",""},
        {"shift_pointer","Unreleased","Unreleased"},
        {"via_view","Unreleased","Unreleased"},
        {"keyed","Released Unreleased","Double_Free Unreleased"},
        {"copied","Released Released Released",""},
        {"assigned_twice","Released Unreleased","Double_Free Unreleased"},
        {"duplicated","Released","Double_Free"},
        {"unknown_slot","Possibly_Released Possibly_Released",""},
        {"sparse","Released Released",""},
        {"inferred","Released Released",""},
        {"shadowed","",""},
        {"nonzero_array","Released",""},
        {"nonzero_many","Released",""},
        {"nonzero_temp","Temp",""},
    })
}

@test
repair_witnesses :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:Analysis
    analyze(t,&a)
    for alloc,i in a.idx.allocations {
        owner:=name(&a,alloc.site)
        if owner=="choose" || owner=="conditional" {
            yes:=e.memory_evidence(&a.lookup,{.Outcome,i,0})
            no:=e.memory_evidence(&a.lookup,{.Other_Branch,i,0})
            testing.expectf(t,yes.stop==.Complete && .Conditional in yes.release_reasons,"%s %v %v",owner,yes.stop,yes.release_reasons)
            testing.expectf(t,no.stop==.No_Release_Observed && no.fate==.Unreleased,"%s opposite %v %v",owner,no.stop,no.fate)
            witness(t,&a,yes.steps[:],[]Event{{.Allocation,owner,"new(int)"},{.Condition,owner,"x"},{.Release,owner,"free(q)" if owner=="conditional" else "free(p if x else q)"}})
        }
        if owner=="interior" {
            path:=e.memory_evidence(&a.lookup,{.Outcome,i,0})
            testing.expect_value(t,path.stop,e.Memory_Evidence_Stop.No_Release_Observed)
            for step in path.steps { testing.expect(t,step.kind!=.Release) }
            witness(t,&a,path.steps[:],[]Event{{.Allocation,owner,"make([]int, 4)"},{.Release_Attempt,owner,"delete(a[1:])"}})
        }
    }
    for w,i in a.o.warnings {
        if w.kind!=.Double_Free || name(&a,w.site)!="repeat_index" { continue }
        testing.expect(t,w.site.source.offset>w.related.source.offset)
        path:=e.memory_evidence(&a.lookup,{.Warning,i,0})
        witness(t,&a,path.steps[:],[]Event{{.Allocation,"repeat_index","new(int)"},{.Release,"repeat_index","free(a[0])"},{.Release,"repeat_index","free(a[0])"}})
    }
}

@test
repair_ledger :: proc(t:^testing.T) {
    for run in ([]proc(){f.selected,f.zero_offset,f.copied,f.sparse,f.inferred,f.nonzero_array,f.nonzero_many}) { observe(t,run,0,0) }
    observe(t,f.skipped,1,0)
    observe(t,f.returned_yes,0,0)
    observe(t,f.returned_no,1,0)
    observe(t,proc(){f.complementary(false); f.complementary(true)},0,0)
    observe(t,proc(){f.reverse(true)},1,0)
    observe(t,proc(){f.reverse(false)},0,0)
    for run in ([]proc(){f.keyed,f.assigned_twice,f.shifted_alias,f.via_view,f.shift_pointer}) { observe(t,run,1,1) }
    observe(t,f.duplicated,0,1)
    observe(t,f.shift_then_free,0,1)
    observe(t,f.via_return,1,1)
    observe(t,f.via_argument,1,1)
    observe(t,f.via_base,0,0)
    observe(t,proc(){f.mixed_view(false)},0,0)
    observe(t,proc(){f.mixed_view(true)},1,1)
    observe(t,proc(){f.statement_choice(true)},1,0)
    observe(t,proc(){f.statement_choice(false)},0,0)
}
