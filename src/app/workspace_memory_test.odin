package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    open_memory_preferences :: proc(t:^testing.T,a:^Editor) {
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        testing.expect(t,cleanup_tab_active(a))
    }

    close_memory_preferences :: proc(t:^testing.T,a:^Editor) {
        testing.expect(t,cleanup_tab_active(a))
        a.tabs.request={kind=.Close,index=a.tabs.active}; service_editor_tab_request(a)
        for tab in a.tabs.items { testing.expect(t,tab.map_kind!=.MemoryOverview) }
    }

    expect_closed_memory_workspace :: proc(t:^testing.T,a:^Editor) {
        data:=report_test_text(t,editor_workspace_path(a))
        state:Workspace_State
        if !testing.expect(t,json.unmarshal(transmute([]u8)data,&state,spec=.JSON)==nil) { return }
        for tab in state.tabs { testing.expect(t,tab.map_kind!=.MemoryOverview) }
        prefs,ok:=state.memory.?
        testing.expect(t,ok && prefs.show_limits && prefs.lists[.Warnings].group==.File)
    }

    @test
    closed_memory_explicit_save_and_unvisited_resave :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_memory_preferences(t,a)
        await_reindexed_memory(t,a)
        v:=&a.cleanup_review
        v.page=.Overview
        path_test_click(t,a,path_test_overview,"File",true)
        testing.expect(t,a.persistence.workspace_dirty && v.lists[.Warnings].filter.group==.File)
        v.show_limits=true
        close_memory_preferences(t,a)
        testing.expect(t,v.show_limits && v.lists[.Warnings].filter.group==.File && a.persistence.workspace_dirty)
        save_workspace(a); await_catalog_export(t,a)
        testing.expect(t,!a.persistence.workspace_dirty && !a.persistence.workspace_failed)
        expect_closed_memory_workspace(t,a)
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,!cleanup_tab_active(b) && len(b.tabs.items)==1 && !b.persistence.workspace_dirty)
        // Save before the first catalog is installed or Memory has been used.
        testing.expect_value(t,save_editor_workspace(b),"")
        expect_closed_memory_workspace(t,b)
        c:=layout_test_open(t,home,root); defer switch_test_close(c)
        testing.expect(t,!cleanup_tab_active(c) && len(c.tabs.items)==1)
        open_memory_preferences(t,c); await_reindexed_memory(t,c)
        testing.expect(t,c.cleanup_review.lists[.Warnings].filter.group==.File && c.cleanup_review.show_limits &&
                       !c.persistence.workspace_dirty)
    }

    @test
    closed_memory_autosave_teardown_and_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        other:=e.join_path(home,"other")
        testing.expect(t,os.make_directory_all(other)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(other,"main.odin"),"package other\nrun :: proc() {}\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.memory_preload_disabled=true; a.memory_investigation_view=.VisualCode
        open_memory_preferences(t,a)
        await_reindexed_memory(t,a)
        v:=&a.cleanup_review
        testing.expect(t,v.page==.Map && !v.show_limits && v.lists[.Warnings].filter.group==.List)
        v.page=.Overview; v.show_limits=true; v.overview_section=.Notes
        f:=&v.lists[.Warnings].filter
        f.group=.File; f.level=.Possible; f.trace=.Incomplete; f.intentional_only=true
        f.length=copy(f.bytes[:],"sample")
        v.lists[.Notes].filter.group=.Kind
        v.lists[.Borrows].filter.group=.Backing
        v.lists[.Procedures].filter.group=.Package
        text_set(&v.filter,"frame"); text_set(&v.channel_filter,"jobs")
        v.handoff_stage=.Received
        a.memory_details_share[.Overview]=0.4
        a.persistence.workspace_dirty=true
        want:=capture_workspace_memory(a)
        close_memory_preferences(t,a)
        testing.expect(t,!v.ready && v.pending==nil && len(v.index.allocations)==0 && capture_workspace_memory(a)==want)
        testing.expect_value(t,save_editor_on_leave(a),"")
        testing.expect(t,!a.persistence.workspace_dirty && a.pending_catalog_root=="")
        expect_closed_memory_workspace(t,a)
        refresh_index(a); await_reindexed_memory(t,a)
        testing.expect(t,v.ready && capture_workspace_memory(a)==want)
        release_unused_memory_review(a)
        testing.expect(t,!v.ready && capture_workspace_memory(a)==want)
        // A real project switch must autosave the last edit after closure.
        open_memory_preferences(t,a)
        v.lists[.Warnings].filter.level=.Confirmed; a.persistence.workspace_dirty=true
        want=capture_workspace_memory(a)
        close_memory_preferences(t,a)
        if !testing.expect(t,open_project_directory(a,other)) { return }
        testing.expect(t,!v.show_limits && v.lists[.Warnings].filter=={} && !a.persistence.workspace_dirty)
        testing.expect(t,a.memory_preload_disabled && a.memory_investigation_view==.VisualCode)
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        open_memory_preferences(t,a)
        v.lists[.Notes].filter.group=.File; a.persistence.workspace_dirty=true
        close_memory_preferences(t,a)
        if !testing.expect(t,open_project_directory(a,root)) { return }
        testing.expect(t,!cleanup_tab_active(a) && len(a.tabs.items)==1 && !a.persistence.workspace_dirty &&
                       capture_workspace_memory(a)==want && a.memory_details_share[.Overview]==0.4)
        expect_closed_memory_workspace(t,a)
        await_reindexed_memory(t,a)
        open_memory_preferences(t,a)
        testing.expect(t,capture_workspace_memory(a)==want && a.memory_preload_disabled && a.memory_investigation_view==.VisualCode)
    }

    @test
    closed_memory_permission_recovery :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        if !fixture_writable(t,root,false) { return }
        defer fixture_writable(t,root,true)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !testing.expect(t,a.persistence.session_only) { return }
        open_memory_preferences(t,a)
        a.cleanup_review.lists[.Warnings].filter.group=.File; a.cleanup_review.show_limits=true
        a.persistence.workspace_dirty=true
        close_memory_preferences(t,a)
        testing.expect(t,!allow_editor_leave(a,proc(_:string)->bool {return false}) && a.persistence.workspace_dirty)
        testing.expect(t,!os.exists(e.metadata_dir(root)) && a.cleanup_review.show_limits)
        if !fixture_writable(t,root,true) { return }
        save_workspace(a); await_catalog_export(t,a)
        testing.expect(t,!a.persistence.session_only && !a.persistence.workspace_dirty)
        expect_closed_memory_workspace(t,a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,!cleanup_tab_active(b))
        open_memory_preferences(t,b)
        testing.expect(t,b.cleanup_review.lists[.Warnings].filter.group==.File && b.cleanup_review.show_limits)
    }

    @test
    closed_memory_preferences_exclude_review_drafts :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project")
        copy_test_project(TRACKING_FIXTURE,root)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        i:=draft_test_select(t,a,"skipped")
        if !testing.expect(t,i>=0 && begin_review_draft(a,i)) { return }
        draft :: "Unpublished private reason"
        text_set(&a.review_draft.reason,draft)
        a.memory_preload_disabled=true
        a.cleanup_review.lists[.Warnings].filter.group=.File; a.cleanup_review.show_limits=true
        a.persistence.workspace_dirty=true
        close_memory_preferences(t,a)
        testing.expect(t,!a.cleanup_review.ready && review_draft_pending(a))
        testing.expect(t,strings.contains(save_editor_on_leave(a),"draft") && !a.persistence.workspace_dirty)
        expect_closed_memory_workspace(t,a)
        testing.expect(t,!strings.contains(report_test_text(t,editor_workspace_path(a)),draft))
        open_memory_preferences(t,a); await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        testing.expect(t,review_draft_matches(a,i) && text_get(&a.review_draft.reason)==draft &&
                       a.cleanup_review.lists[.Warnings].filter.group==.File && a.cleanup_review.show_limits)
    }

    @test
    closed_memory_investigation_cannot_restore_old_filters :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project")
        copy_test_project(TRACKING_FIXTURE,root)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        i:=draft_test_select(t,a,"skipped")
        v:=&a.cleanup_review
        if !testing.expect(t,i>=0 && v.path_choice.valid && v.overview_section==.Warnings) { return }
        a.tabs.request={kind=.MemorySite,path=memory_graph_bookmark(v)}; service_editor_tab_request(a)
        if !testing.expect(t,len(a.tabs.items)==2 && memory_path_current(a,a.tabs.items[1].path)) { return }
        switch_editor_tab(a,0)
        v.lists[.Warnings].filter.group=.File; v.show_limits=true
        f:=&v.lists[.Warnings].filter
        f.length=copy(f.bytes[:],"new search")
        a.persistence.workspace_dirty=true
        close_memory_preferences(t,a)
        // Parking the investigation used to replay the entire old filter.
        new_editor_tab(a)
        testing.expect(t,v.lists[.Warnings].filter.group==.File)
        testing.expect_value(t,string(f.bytes[:f.length]),"new search")
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_closed_memory_workspace(t,a)
    }
}
