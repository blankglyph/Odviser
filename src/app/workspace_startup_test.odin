package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    @test
    workspace_edits_before_catalog_installation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        first:=switch_test_open(t,home,root)
        thread.join(first.index_job.worker)
        testing.expect(t,os.exists(editor_index_cache_path(first)))
        ensure_editor_tab(first)
        first.include_tests=false; first.catalog_filters_open=false; first.favorite_only=false
        testing.expect_value(t,save_editor_workspace(first),"")
        switch_test_close(first)

        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        thread.join(a.index_job.worker) // No UI service yet, even if the worker finished immediately.
        testing.expect(t,a.catalog==nil && !a.persistence.workspace_dirty && a.index_job.catalog.syntax_pending)
        a.include_tests=true; a.favorite_only=true; a.catalog_filters_open=true
        text_set(&a.filter_tag,"urgent"); a.persistence.workspace_dirty=true
        service_index_job(a)
        testing.expect(t,a.catalog!=nil && a.persistence.workspace_dirty)
        testing.expect(t,a.include_tests && a.favorite_only && a.catalog_filters_open && text_get(&a.filter_tag)=="urgent")
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,b.include_tests && b.favorite_only && b.catalog_filters_open && text_get(&b.filter_tag)=="urgent" && !b.persistence.workspace_dirty)
        thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,b.include_tests && b.favorite_only && b.catalog_filters_open && text_get(&b.filter_tag)=="urgent")
    }

    @test
    workspace_save_during_discovery_preserves_tabs_and_memory :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        file:=e.join_path(root,"main.odin")
        first:=switch_test_open(t,home,root)
        ensure_editor_tab(first); first.view_mode=.Source; open_source(first,{file=file,line=2})
        new_editor_tab(first); first.tabs.items[1].map_kind=.MemoryOverview
        first.cleanup_review.show_limits=true; first.cleanup_review.page=.Map
        first.cleanup_review.lists[.Warnings].scroll=75
        text_set(&first.query,"saved search"); first.left_width=333
        testing.expect_value(t,save_editor_workspace(first),"")
        switch_test_close(first)

        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        gate:bool; hold_catalog_index(a,&gate)
        if !testing.expect(t,cleanup_tab_active(a) && len(a.tabs.items)==2 && !a.persistence.workspace_dirty) { return }
        testing.expect(t,a.left_width==333 && text_get(&a.query)=="saved search" && a.cleanup_review.show_limits && a.cleanup_review.page==.Map)
        a.tabs.request={kind=.Select,index=0}; service_editor_tab_request(a)
        testing.expect(t,a.tabs.active==0 && !main_menu_enabled(a,.Relationships) && a.source_text=="")
        a.definition_links_enabled=false; a.source_side_tab=.Inspector
        a.include_dependencies=true; a.show_inactive=true; a.hidden_catalog_kinds={.Type}
        a.left_width=376; a.memory_details_share[.Map]=0.63
        a.cleanup_review.show_limits=false; a.cleanup_review.page=.Overview
        text_set(&a.query,"updated"); text_set(&a.filter_package,"sample")
        a.persistence.workspace_dirty=true
        save_workspace(a)
        testing.expect(t,a.pending_catalog_root==root && !a.persistence.workspace_dirty && !a.persistence.workspace_failed)
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,b.left_width==376 && b.memory_details_share[.Map]==0.63 && !b.cleanup_review.show_limits && b.cleanup_review.page==.Overview)
        testing.expect(t,b.include_dependencies && b.show_inactive && b.hidden_catalog_kinds=={.Type} && text_get(&b.filter_package)=="sample")
        testing.expect(t,!b.definition_links_enabled && b.source_side_tab==.Inspector && text_get(&b.query)=="updated")
        await_reindexed_memory(t,b)
        testing.expect(t,same_path(b.source_location.file,file) && strings.contains(b.source_text,"helper") && b.cleanup_review.lists[.Warnings].scroll==75)
        b.favorite_only=true; b.persistence.workspace_dirty=true
        testing.expect_value(t,save_editor_workspace(b),"")

        a.tabs.request={kind=.New}; service_editor_tab_request(a)
        a.tabs.request={kind=.Close,index=0}; service_editor_tab_request(a)
        testing.expect(t,len(a.tabs.items)==2 && a.tabs.active==1 && main_menu_enabled(a,.Source))
        sync.atomic_store(&gate,true); thread.join(a.index_job.worker)
        await_catalog_export(t,a); service_index_job(a)
        testing.expect(t,os.exists(catalog_save_path(root)) && a.source_text=="" && a.tabs.active==1 && len(a.tabs.items)==2)
        switch_editor_tab(a,0)
        prepare_cleanup_review(a)
        a.cleanup_review.lists[.Warnings].filter.group=.File
        text_set(&a.cleanup_review.channel_filter,"changed"); a.persistence.workspace_dirty=true
        await_reindexed_memory(t,a)
        testing.expect(t,cleanup_tab_active(a) && a.cleanup_review.lists[.Warnings].filter.group==.File && text_get(&a.cleanup_review.channel_filter)=="changed")
        testing.expect(t,strings.contains(save_editor_workspace(a),"changed") && a.persistence.workspace_dirty)
    }

    @test
    workspace_failed_index_switch_and_recovery :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        other:=e.join_path(home,"fresh")
        testing.expect(t,os.make_directory_all(other)==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        ensure_editor_tab(a); a.view_mode=.Source
        open_source(a,{file=e.join_path(root,"main.odin"),line=2})
        a.include_tests=true; a.persistence.workspace_dirty=true
        if !testing.expect(t,open_project_directory(a,other) && !a.include_tests && !a.persistence.workspace_dirty) { return }
        scope:=analysis_scope_path(root)
        testing.expect_value(t,e.write_metadata_file(scope,transmute([]u8)string("{")),"")
        if !testing.expect(t,open_project_directory(a,root) && a.index_job==nil && a.include_tests && !a.persistence.workspace_dirty) { return }
        a.include_tests=false; a.catalog_filters_open=true; text_set(&a.filter_tag,"early")
        a.persistence.workspace_dirty=true
        if !testing.expect(t,open_project_directory(a,other) && !a.catalog_filters_open && a.filter_tag.length==0) { return }
        testing.expect(t,os.remove(scope)==nil)
        if !testing.expect(t,open_project_directory(a,root) && !a.include_tests && a.catalog_filters_open && text_get(&a.filter_tag)=="early") { return }
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,strings.contains(a.source_text,"helper") && !a.persistence.workspace_dirty)
    }

    @test
    workspace_relationship_controls_before_preview :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        first:=switch_test_open(t,home,root)
        thread.join(first.index_job.worker); service_index_job(first); ensure_editor_tab(first)
        first.view_mode=.Relationships; open_relations(first,.Call)
        old_key:=strings.clone(first.view_key)
        testing.expect_value(t,save_editor_workspace(first),"")
        switch_test_close(first)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        e.destroy_job(a.index_job)
        retired:bool; a.index_job=switch_test_job(a,.Index,&retired)
        for !e.job_preview_ready(a.index_job) { thread.yield() }
        testing.expect(t,a.view_mode==.Relationships && a.catalog==nil && !a.persistence.workspace_dirty)
        a.relation_depth=3; a.group_by_file=false; a.include_tests=true
        a.relationship_filters=e.Relationship_Filter{.Call,.Type}
        graph_sidebar_set_open(a,true)
        service_index_job(a)
        testing.expect(t,!e.job_done(a.index_job) && a.viewing && a.view_mode==.Relationships && a.graph_sidebar_open)
        testing.expect(t,a.relation_depth==3 && !a.group_by_file && a.include_tests && active_relationship_filters(a)=={.Call,.Type})
        testing.expect(t,a.view_key!=old_key && a.view_key==relationship_view_key(a) && a.persistence.workspace_dirty)
    }
}
