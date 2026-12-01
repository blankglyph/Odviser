package acceptance

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
memory_regions_respect_marks_ignore_and_defer_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_regions"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&idx,&catalog)
    counts:=make(map[string]int)
    for reset,ri in idx.resets {
        proc_name:=catalog.entries[reset.site.entry].name
        counts[proc_name]+=1
        findings:=e.cleanup_findings(&idx,ri)
        groups:[e.Cleanup_Kind][dynamic]string
        for item in findings.items {
            if item.site.entry==reset.site.entry { append(&groups[item.kind],item.site.label) }
        }
        allocations:=groups[.Allocation][:]
        switch proc_name {
        case "nested_regions":
            expected:="last" if strings.contains(reset.site.text,"(inner)") else "middle"
            testing.expect(t,slice.equal(allocations,[]string{expected}))
        case "end_regions":
            wanted:="scratch" if reset.scoped else "keep"
            testing.expectf(t,slice.equal(allocations,[]string{wanted}),"%s should retire only %s, got %v",reset.site.text,wanted,allocations)
            testing.expect(t,slice.contains(groups[.At_Reset][:],wanted))
            testing.expect(t,slice.contains(groups[.Later_Read][:],wanted))
            testing.expect(t,!slice.contains(groups[.Later_Read][:],"keep" if reset.scoped else "scratch"))
        case "guard_then_defer","opposite_order":
            first:=reset.scoped==(proc_name=="guard_then_defer")
            testing.expect_value(t,len(allocations),int(first))
            testing.expect_value(t,slice.contains(allocations,"inside"),first)
            for other in idx.resets {
                if other.site.entry==reset.site.entry && other.scoped!=reset.scoped {
                    testing.expect_value(t,reset.site.order<other.site.order,first)
                }
            }
        case "deferred_after_return":
            expected:="inside" if reset.scoped else "keep"
            testing.expect(t,slice.equal(allocations,[]string{expected}))
            if !reset.scoped { testing.expect(t,slice.equal(groups[.Later_Read][:],[]string{"keep"})) }
        case "conditional_guard":
            testing.expect(t,slice.equal(allocations,[]string{"state.conditional"}))
            for item in findings.items {
                if item.kind==.Allocation && item.site.entry==reset.site.entry {
                    testing.expect_value(t,e.cleanup_guard_parameter(&idx,&catalog,item.site),"!skip" if reset.scoped else "skip")
                }
            }
        case "rebuild":
            if reset.scoped { testing.expect(t,slice.equal(allocations,[]string{"scratch"})) }
            else {
                testing.expect(t,slice.equal(groups[.Prior_Allocation][:],[]string{"state.cached"}))
                testing.expect(t,slice.equal(groups[.Prior_Store][:],[]string{"state.cached"}))
            }
        case "reset_now":
            candidates:=make(map[string]bool)
            for item in findings.items { if item.kind==.Allocation { candidates[catalog.entries[item.site.entry].name]=true } }
            testing.expect(t,candidates["reset_via_call"] && candidates["disabled_guard"])
            testing.expect(t,!candidates["conditional_guard"] && !candidates["guard_then_defer"])
        case "reset_via_call":
            testing.expect_value(t,len(allocations),0)
        case "individual_before_reset":
            testing.expect(t,slice.equal(allocations,[]string{"keep"}))
        }
    }
    testing.expect_value(t,counts["disabled_guard"],0)
    testing.expect_value(t,counts["same_temp"],0)
    testing.expect_value(t,counts["reset_now"],1)
    testing.expect_value(t,counts["reset_via_call"],1)
    testing.expect_value(t,counts["individual_before_reset"],1)
    for name in ([]string{"end_regions","nested_regions","guard_then_defer","opposite_order","deferred_after_return","conditional_guard","rebuild","scoped_calls"}) {
        testing.expect_value(t,counts[name],2)
    }
    returned:=false
    for alloc in idx.allocations { if catalog.entries[alloc.site.entry].name=="disabled_guard" && strings.contains(alloc.site.text,"fmt.tprintf") { returned=true } }
    testing.expect(t,returned,"Ignoring the guard leaves the returned allocation visible")

    checked:=0
    for store,si in idx.stores {
        if catalog.entries[store.site.entry].name!="scoped_calls" { continue }
        evidence:=e.memory_reset_evidence(&idx,&overview,{.Store,si})
        testing.expect(t,!evidence.limited)
        for reset,ri in idx.resets {
            if reset.site.entry!=store.site.entry { continue }
            shown:=slice.contains(evidence.confirmed[:],ri) || slice.contains(evidence.possible[:],ri)
            testing.expectf(t,shown==(reset.scoped==(store.site.label=="state.inside")),"%s for %s",reset.site.text,store.site.label)
        }
        checked+=1
    }
    testing.expect_value(t,checked,2)
    notes:=0
    for w in overview.warnings {
        if w.kind!=.Arena_Release || catalog.entries[w.site.entry].name!="unsupported_free" { continue }
        evidence:=e.memory_reset_evidence(&idx,&overview,w.reset_subject,w.allocator)
        testing.expectf(t,len(evidence.confirmed)==1 && len(evidence.possible)==0,"Rejected free evidence: %v",evidence)
        notes+=1
    }
    testing.expect_value(t,notes,1)
}
