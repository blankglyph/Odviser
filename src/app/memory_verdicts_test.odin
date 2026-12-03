package main

import "core:mem"
import "core:strings"
import "core:testing"
import ui "../ui"

verdict_test_warning :: proc(a:^Editor,title:string) -> int {
    v:=&a.cleanup_review
    for w,i in v.overview.warnings { if memory_warning_title(&v.overview,w)==title { return i } }
    return -1
}

// A finding says what goes wrong in terms of the code: which operation
// retires the memory, and which access or release follows it.
@test
memory_warning_consequence_names_what_retires_the_memory :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    {
        a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
        v:=&a.cleanup_review
        i:=verdict_test_warning(a,"Temp memory stored in State.title")
        if !testing.expect(t,i>=0) { return }
        text:=memory_warning_consequence(a,v.overview.warnings[i])
        testing.expectf(t,strings.contains(text,"State.title keeps a pointer into temp memory.") &&
            strings.contains(text,"The deferred free_all(context.temp_allocator) at frame.odin:10 retires it when frame returns"),"%q",text)
        // The details show it under the finding's title.
        v.page=.Overview; v.overview_section=.Warnings
        memory_list_prepare(a,.Warnings)
        for r in v.lists[.Warnings].rows { if memory_row_has(r,i) { memory_list_choose(v,r,"") } }
        ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
        testing.expect(t,map_test_text(a,"State.title keeps a pointer into temp memory.",false))
    }
    {
        a:=path_test_editor("tests/fixtures/memory_warning_paths"); defer path_test_close(a)
        v:=&a.cleanup_review
        found:=false
        for w in v.overview.warnings {
            if w.kind!=.Use_After_Free || w.site.text!="record.pair" { continue }
            text:=memory_warning_consequence(a,w); found=true
            testing.expectf(t,strings.has_prefix(text,"record.pair at paths.odin:15 reads memory that free(record) at paths.odin:16 may have released"),"%q",text)
            break
        }
        testing.expect(t,found)
    }
    // Every finding about a release, a reset or a missing release says what
    // it leads to, in each fixture that produces one.
    for fixture in ([]string{"tests/fixtures/memory_overview","tests/fixtures/memory_release","tests/fixtures/memory_order",
                             "tests/fixtures/memory_loops","tests/fixtures/memory_warning_paths","tests/fixtures/memory_verdicts"}) {
        a:=path_test_editor(fixture)
        v:=&a.cleanup_review
        for w in v.overview.warnings {
            explained:=false
            #partial switch w.kind {
            case .Temp_Escape,.Double_Free,.Unreleased,.No_Release: explained=true
            case .Use_After_Free: explained=w.borrow_row==0 && w.has_related
            }
            if explained { testing.expectf(t,memory_warning_consequence(a,w)!="","%s: %s has no consequence",fixture,memory_warning_title(&v.overview,w)) }
        }
        path_test_close(a)
    }
}

// A reset or invalidating operation says which test it depends on and gives
// one verdict on what it leaves behind.
@test
memory_resets_name_their_condition_and_give_a_verdict :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_verdicts"); defer path_test_close(a)
    v:=&a.cleanup_review
    guarded,plain:=-1,-1
    for r,i in v.index.resets {
        if a.catalog.entries[r.site.entry].name=="frame" { guarded=i }
        if a.catalog.entries[r.site.entry].name=="scratch" { plain=i }
    }
    if !testing.expect(t,guarded>=0 && plain>=0) { return }

    select_cleanup_reset(v,guarded)
    testing.expect_value(t,memory_condition_text(a,v.index.resets[guarded].site,"This reset"),"This reset runs only when count > 10.")
    verdict:=cleanup_reset_verdict(v)
    testing.expectf(t,strings.contains(verdict,"1 later operation may use memory this reset retires"),"%q",verdict)
    v.page=.Resets
    ui.begin(&a.ui); cleanup_result_panel(a,{0,0,1400,1000}); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"This reset runs only when count > 10.") && map_test_text(a,"1 later operation may use",false))

    select_cleanup_reset(v,plain)
    testing.expect_value(t,memory_condition_text(a,v.index.resets[plain].site,"This reset"),"")
    verdict=cleanup_reset_verdict(v)
    testing.expectf(t,strings.contains(verdict,"no read through") && !strings.contains(verdict,"may use"),"%q",verdict)

    // The Invalidation page names the same condition and gives its own verdict.
    memory_invalidation_prepare(v)
    for event,id in v.invalidation.index.events {
        if event.kind!=.Reset || event.site.source!=v.index.resets[guarded].site.source { continue }
        memory_invalidation_select(v,id)
        testing.expect_value(t,memory_condition_text(a,event.site,"This operation"),"This operation runs only when count > 10.")
        testing.expect(t,strings.contains(memory_invalidation_verdict(a),"retired storage"))
    }

    // Across fixtures, a reset reads as clean exactly when nothing crosses it.
    for fixture in ([]string{"tests/fixtures/memory_overview","tests/fixtures/cleanup_review","tests/fixtures/memory_verdicts"}) {
        b:=path_test_editor(fixture)
        w:=&b.cleanup_review
        for _,i in w.index.resets {
            select_cleanup_reset(w,i)
            clean:=w.counts[.References]==0 && w.counts[.Later_Uses]==0
            testing.expect_value(t,strings.has_prefix(cleanup_reset_verdict(w),"Nothing traced"),clean)
        }
        path_test_close(b)
    }
}
