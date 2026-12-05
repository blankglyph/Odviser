package main

import "core:encoding/json"
import "core:mem"
import "core:testing"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    expect_review_preferences :: proc(t:^testing.T,a:^Editor,want:Memory_List_Filter) {
        testing.expect(t,a.cleanup_review.lists[.Warnings].filter==want && !a.persistence.workspace_dirty)
        data:=report_test_text(t,editor_workspace_path(a))
        state:Workspace_State
        if !testing.expect(t,json.unmarshal(transmute([]u8)data,&state,spec=.JSON)==nil) { return }
        prefs,ok:=state.memory.?
        f:=prefs.lists[.Warnings]; search:=want.bytes
        testing.expect(t,ok && prefs.show_limits==a.cleanup_review.show_limits && f.group==want.group &&
                       f.intentional_only==want.intentional_only && f.level==want.level && f.trace==want.trace &&
                       f.search==string(search[:want.length]))
    }

    @test
    memory_review_inspect_keeps_filters :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project")
        copy_test_project(TRACKING_FIXTURE,root)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        v:=&a.cleanup_review; v.page=.Overview
        i:=draft_test_select(t,a,"skipped")
        if !testing.expect(t,memory_save_disposition(a,i,"Reviewed",true)) { return }
        path_test_click(t,a,path_test_overview,"File",true)
        path_test_click(t,a,path_test_overview,"Intentional only",true)
        list:=&v.lists[.Warnings]; want:=list.filter
        testing.expect(t,want.group==.File && want.intentional_only && a.persistence.workspace_dirty)
        save_workspace(a); await_catalog_export(t,a)
        path_test_click(t,a,path_test_overview,"Review and export",true)
        path_test_click(t,a,path_test_overview,"Saved intentional findings (1)",true)
        path_test_click(t,a,path_test_overview,"Inspect intentional finding",true)
        ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
        testing.expect(t,v.item==i && !list.selected_hidden && v.group!="" && list.open[{.File,v.group}])
        expect_review_preferences(t,a,want)
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_review_preferences(t,a,want)

        b:=draft_test_open(t,home,root); defer switch_test_close(b)
        expect_review_preferences(t,b,want)
        v=&b.cleanup_review; list=&v.lists[.Warnings]
        filter_test_type(t,b,"Search warnings","no such warning")
        want=list.filter
        testing.expect(t,want.length>0)
        path_test_click(t,b,path_test_overview,"Review and export",true)
        path_test_click(t,b,path_test_overview,"Saved intentional findings (1)",true)
        path_test_click(t,b,path_test_overview,"Inspect intentional finding",true)
        ui.begin(&b.ui); path_test_overview(b); ui.end(&b.ui)
        testing.expect(t,v.item==tracking_test_warning(b,"skipped") && list.filter==want && list.selected_hidden &&
                       map_test_text(b,"Selected finding outside filters") && len(build_memory_report(b,.Filtered).rows)==0)
        path_test_click(t,b,path_test_details,"Review finding",true)
        path_test_click(t,b,path_test_details,"Reopen finding",true)
        path_test_click(t,b,path_test_overview,"Clear",true)
        ui.begin(&b.ui); path_test_overview(b); ui.end(&b.ui)
        _,accepted:=memory_disposition(b,v.item)
        testing.expect(t,!accepted && list.filter.intentional_only && list.count==0 && map_test_text(b,"Selected finding outside filters"))
        path_test_click(t,b,path_test_overview,"Intentional only",true)
        ui.begin(&b.ui); path_test_overview(b); ui.end(&b.ui)
        testing.expect(t,!list.selected_hidden && !map_test_text(b,"Selected finding outside filters"))
    }

    @test
    memory_review_resume_keeps_filters :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project"); other:=e.join_path(home,"other")
        copy_test_project(TRACKING_FIXTURE,root); copy_test_project(TRACKING_FIXTURE,other)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        v:=&a.cleanup_review; v.page=.Overview; v.show_limits=true
        i:=draft_test_select(t,a,"skipped")
        path_test_click(t,a,path_test_overview,"File",true)
        want:=v.lists[.Warnings].filter
        testing.expect(t,want.group==.File)
        save_workspace(a); await_catalog_export(t,a)
        path_test_click(t,a,path_test_details,"Review finding",true)
        text_set(&a.review_draft.reason,"Still editing")
        path_test_click(t,a,path_test_overview,"Procedures (")
        path_test_click(t,a,path_test_overview,"Review and export",true)
        path_test_click(t,a,path_test_overview,"Resume review",true)
        ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
        testing.expect(t,v.overview_section==.Warnings && v.item==i && v.reviews.editor_open &&
                       text_get(&a.review_draft.reason)=="Still editing" && !v.lists[.Warnings].selected_hidden)
        expect_review_preferences(t,a,want)
        path_test_click(t,a,path_test_details,"Discard draft",true)
        testing.expect(t,!review_draft_pending(a))
        close_memory_preferences(t,a)
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_review_preferences(t,a,want)
        if !testing.expect(t,open_project_directory(a,other)) { return }
        testing.expect(t,v.lists[.Warnings].filter=={} && !v.show_limits)
        await_reindexed_memory(t,a)
        if !testing.expect(t,open_project_directory(a,root)) { return }
        await_reindexed_memory(t,a); open_memory_preferences(t,a)
        testing.expect(t,v.show_limits)
        expect_review_preferences(t,a,want)
    }
}
