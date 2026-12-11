package main

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    // Stop polling at the publication boundary so even a one-line project
    // deterministically exercises the pending UI before the final handoff.
    pending_sites_fixture :: proc(t:^testing.T,a:^Editor)->bool {
        index_cache_test_service(t,a)
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        prepare_cleanup_review(a)
        job:=a.cleanup_review.pending
        if !testing.expect(t,job!=nil) { return false }
        thread.join(job.worker)
        return testing.expect(t,current_memory_sites(a)==job && len(job.sites)>0 && !a.cleanup_review.ready)
    }

    draw_pending_sites :: proc(a:^Editor) { memory_overview_progress(a,{0,0,960,600}) }

    @test
    memory_sites_navigate_and_replace :: proc(t:^testing.T) {
        when ODIN_OS!=.Windows && ODIN_OS!=.Linux { return }
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a,path:=handoff_fixture(t); defer switch_test_close(a)
        v:=&a.cleanup_review
        v.lists[.Procedures].filter.group=.File
        text_set(&a.review_draft.reason,"verify caller"); a.review_draft.instances=1
        index_cache_test_service(t,a)
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        loc:e.Source_Location
        {
            // The ordinary worker cannot finish its cache save until the
            // click has opened Source. Never hold the lock across teardown.
            sync.mutex_lock(&e.memory_writer_mutex); defer sync.mutex_unlock(&e.memory_writer_mutex)
            prepare_cleanup_review(a)
            job:=v.pending
            for !sync.atomic_load(&job.sites_ready) && !thread.is_done(job.worker) &&
                e.memory_progress_snapshot(&job.progress).stage!=.Saving { thread.yield() }
            if !testing.expect(t,current_memory_sites(a)==job && len(job.sites)>0) { return }
            loc=job.sites[0].source
            ui.begin(&a.ui); draw_pending_sites(a); ui.end(&a.ui)
            testing.expect(t,map_test_text(a,"Warnings and lifetimes pending",false) && !map_test_text(a,"Warnings (0)",false))
            testing.expect(t,len(v.overview.allocations)==0 && len(v.map_model.sources)==0)
            if !testing.expect(t,memory_overview_click_text(a,draw_pending_sites,"first  ·") && a.tabs.request.site_row==1) { return }
            service_editor_tab_request(a)
            testing.expect(t,!thread.is_done(job.worker) && !v.ready && a.view_mode==.Source && a.source_location==loc &&
                             a.source_view_target_line==loc.line && a.source_view_reveal_offset==loc.offset+1)
        }
        await_memory_review(a)
        if !testing.expect(t,v.ready && v.pending==nil && v.has_site && v.site.source==loc && v.subject.kind==.Allocation) { return }
        testing.expect(t,v.page==.Overview && v.overview_section==.Procedures && v.item>=0 &&
                         v.overview.procedures[v.item].entry==v.site.entry && v.index.allocations[v.subject.index].site==v.site)
        testing.expect(t,v.lists[.Procedures].filter.group==.File && review_draft_pending(a) && text_get(&a.review_draft.reason)=="verify caller")
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        ui.begin(&a.ui); memory_overview_panel(a,{0,0,1300,500}); memory_details_panel(a,{0,500,1300,500}); ui.end(&a.ui)
        testing.expect(t,v.has_site && v.site.source==loc && map_test_text(a,"Analysis complete",false))
        testing.expect(t,strings.contains(memory_site_status(v,-1),"unavailable"))
        v.overview.limited=true
        testing.expect(t,strings.contains(memory_site_status(v,0),"Limited"))
        v.overview.limited=false
        if !testing.expect(t,len(v.overview.allocations[0].outcomes)>0) { return }
        v.overview.allocations[0].outcomes[0].fate=.Unresolved
        testing.expect(t,strings.contains(memory_site_status(v,0),"uncertain"))
        refresh_index(a); await_reindexed_memory(t,a)
        testing.expect(t,v.cache_hit && v.has_site && v.site.source.file==path && v.site.source.offset==loc.offset)
        testing.expect(t,v.lists[.Procedures].filter.group==.File && review_draft_pending(a))
        handoff_edit(t,path); refresh_index(a); expect_handoff_edit(t,a)
        testing.expect(t,!v.has_site)
    }

    @test
    memory_sites_reject_retired_requests :: proc(t:^testing.T) {
        when ODIN_OS!=.Windows && ODIN_OS!=.Linux { return }
        for change in ([]string{"edit","refresh","cancel","tests","config","switch","unguarded"}) {
            arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
            context.allocator=mem.dynamic_arena_allocator(&arena)
            a,path:=handoff_fixture(t); defer switch_test_close(a)
            if !pending_sites_fixture(t,a) { return }
            v:=&a.cleanup_review
            request:=Tab_Request{kind=.MemorySite,site_generation=v.generation,site_row=1}
            switch change {
            case "edit": handoff_edit(t,path)
            case "refresh": refresh_index(a)
            case "cancel": dismiss_cleanup_review(v)
            case "tests": a.include_tests=!a.include_tests
            case "config": append(&a.project.config.defines,"CHANGED=true")
            case "switch":
                other:=e.join_path(a.local_root,"second")
                copy_test_project("tests/fixtures/memory_call_fates",other)
                if !testing.expect(t,open_project_directory(a,other)) { return }
                if !pending_sites_fixture(t,a) { return }
                testing.expect(t,v.generation!=request.site_generation)
            case "unguarded": a.index_job.source_guard.incomplete=true
            }
            count:=len(a.tabs.items)
            a.tabs.request=request; service_editor_tab_request(a)
            testing.expect(t,len(a.tabs.items)==count && !v.ready,change)
            if change=="switch" { testing.expect(t,current_memory_sites(a)!=nil && v.pending.chosen_site==0) }
            else { testing.expect(t,current_memory_sites(a)==nil,change) }
            if change=="edit" { expect_handoff_edit(t,a) }
            if change=="cancel" {
                label,_,_:=project_loading_progress(a)
                testing.expect_value(t,label,"Stopping memory analysis…")
                reap_cleanup_review(v); testing.expect(t,v.pending==nil && !v.ready)
            }
            if change=="unguarded" { await_reindexed_memory(t,a); testing.expect(t,v.ready) }
        }
    }

    @test
    memory_sites_final_views_match_clean_analysis :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); project:=e.join_path(home,"fixture")
        copy_test_project("tests/fixtures/cleanup_review",project)
        a:=switch_test_open(t,home,project); defer switch_test_close(a)
        await_reindexed_memory(t,a)
        v:=&a.cleanup_review
        if !testing.expect(t,v.ready && len(v.index.resets)>0 && len(v.overview.allocations)>0) { return }
        clean:=Cleanup_Review_View{catalog=a.catalog}
        clean.index=e.build_cleanup_index(a.catalog,a.include_tests)
        clean.overview=e.memory_overview(&clean.index,a.catalog)
        memory_section_counts(&clean)
        testing.expect(t,v.section_counts==clean.section_counts && memory_has_limits(v)==memory_has_limits(&clean))
        testing.expect(t,memory_cache_test_rows(t,v)==memory_cache_test_rows(t,&clean))
        map_test_reconcile(t,a)
        if !testing.expect(t,len(v.index.resets)==len(clean.index.resets)) { return }
        v.page=.Resets
        for _,i in clean.index.resets {
            expected:=e.cleanup_findings(&clean.index,i)
            request_cleanup_reset(v,i); await_memory_review(a)
            if !testing.expect(t,v.ready && v.reset==i && !v.reset_requested && v.result.limited==expected.limited &&
                               v.counts[.All]==len(expected.items) && len(v.result.items)==len(expected.items)) { return }
            for item,j in expected.items { testing.expect(t,v.result.items[j]==item) }
        }
    }
}
