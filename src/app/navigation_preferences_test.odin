package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    preference_fixture :: proc(t:^testing.T,home:string) -> string {
        root:=persistence_fixture(t,home)
        testing.expect(t,os.write_entire_file(e.join_path(root,"extra_test.odin"),
            "package sample\nfrom_test :: proc() { run(); p:=new(int); free(p) }\n")==nil)
        return root
    }

    open_preference_map :: proc(t:^testing.T,a:^Editor) {
        run:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        if !testing.expect(t,run!=nil) { return }
        a.preferred_view_mode=.Relationships
        if !apply_declaration_selection_mode(a,run) { open_declaration_relationships(a,run) }
        testing.expect(t,relation_view(a))
    }

    expect_preference_map :: proc(t:^testing.T,a:^Editor) {
        testing.expect(t,a.include_tests && a.include_dependencies && a.show_inactive)
        testing.expect(t,relation_view(a) && a.view_key==relationship_view_key(a))
        found:=false
        for node in a.view.nodes { if strings.has_suffix(node.callee,"::from_test") { found=true } }
        testing.expect(t,found,"Relationships includes the test caller")
    }

    expect_saved_preferences :: proc(t:^testing.T,a:^Editor) {
        data:=report_test_text(t,editor_workspace_path(a))
        testing.expect(t,!strings.contains(data,"\"options\"") && !strings.contains(data,"\"include_tests\""))
        state:Workspace_State
        testing.expect(t,json.unmarshal(transmute([]u8)data,&state,spec=.JSON)==nil)
        testing.expect(t,state.tests && state.dependencies && state.inactive)
    }

    @test
    dormant_relationships_keep_project_preferences :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=preference_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a)
        old:=strings.clone(a.view_key)
        testing.expect(t,!a.include_tests && !a.include_dependencies && !a.show_inactive)
        await_memory_review(a)
        testing.expect(t,a.cleanup_review.ready && !a.cleanup_review.tests && len(a.cleanup_review.index.allocations)==1)
        switch_view_mode(a,.Source)
        a.include_tests=true; a.include_dependencies=true; a.show_inactive=true
        catalog_visibility_changed(a)
        testing.expect(t,!a.cleanup_review.ready && a.persistence.workspace_dirty)
        save_workspace(a); await_catalog_export(t,a)
        expect_saved_preferences(t,a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            catalog:=editor.catalog
            testing.expect(t,editor.view_mode==.Source && editor.include_tests && !editor.persistence.workspace_dirty)
            switch_view_mode(editor,.Relationships)
            expect_preference_map(t,editor)
            testing.expect(t,editor.view_key!=old && !editor.persistence.workspace_dirty)
            await_reindexed_memory(t,editor)
            v:=&editor.cleanup_review
            testing.expect(t,v.ready && v.tests && len(v.index.allocations)==2)
            generation:=v.generation
            switch_view_mode(editor,.VisualCode)
            testing.expect(t,editor.view_mode==.VisualCode)
            switch_view_mode(editor,.Relationships)
            expect_preference_map(t,editor)
            prepare_cleanup_review(editor)
            testing.expect(t,v.generation==generation && v.pending==nil && editor.catalog==catalog)
        }
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_saved_preferences(t,a)
    }

    @test
    visibility_change_retires_only_mismatched_memory :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=preference_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.memory_preload_disabled=true
        catalog:=a.catalog
        v:=&a.cleanup_review
        prepare_cleanup_review(a)
        if !testing.expect(t,v.pending!=nil && !v.pending.tests) { return }
        thread.join(v.pending.worker)
        a.include_tests=true; catalog_visibility_changed(a)
        service_memory_preload(a)
        testing.expect(t,!v.ready && v.pending==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,v.ready && v.tests && len(v.index.allocations)==2)
        generation:=v.generation
        a.include_dependencies=true; a.show_inactive=true; catalog_visibility_changed(a)
        testing.expect(t,v.ready && v.generation==generation && v.pending==nil)
        a.include_tests=false; catalog_visibility_changed(a)
        testing.expect(t,!v.ready && v.pending==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,v.ready && !v.tests && len(v.index.allocations)==1 && a.catalog==catalog)
    }

    @test
    call_path_history_uses_live_tab_and_workspace_filters :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=preference_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        run:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        if !testing.expect(t,run!=nil) { return }
        a.view_mode=.Relationships; a.group_by_file=false; a.relation_depth=2
        open_relations(a,.Call,run.key)
        set_relationship_filters(a,{.Call})
        a.view.pan={62,48}
        start_call_query(a,run)
        incoming:=a.call_query; incoming.mode=.Incoming
        if !testing.expect(t,open_call_query(a,incoming) && len(a.view.links)==0 && len(a.navigation)==1) { return }
        old_path:=strings.clone(a.view_key)
        set_relationship_file_grouping(a,true)
        switch_view_mode(a,.Source)
        new_editor_tab(a)
        a.group_by_file=false; a.relation_depth=1
        open_preference_map(t,a)
        set_relationship_filters(a,{.Call,.Type})
        a.include_dependencies=true; a.include_tests=true; a.show_inactive=true
        catalog_visibility_changed(a)
        expect_preference_map(t,a)
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            switch_editor_tab(editor,0)
            if !testing.expect(t,editor.view_mode==.Source) { return }
            switch_view_mode(editor,.Relationships)
            if !testing.expect(t,call_path_active(editor) && editor.call_query.mode==.Incoming && len(editor.navigation)==1) { return }
            testing.expect(t,editor.view_key!=old_path && strings.has_suffix(editor.view_key,":true:true:true") &&
                           len(editor.view.links)==1 && editor.relationship_files.active)
            return_from_call_path(editor)
            expect_preference_map(t,editor)
            testing.expect(t,!editor.relation_overview && editor.relation_kind==.Call && editor.relation_depth==2 &&
                           editor.group_by_file && editor.relationship_files.active && active_relationship_filters(editor)=={.Call} &&
                           editor.view.pan=={62,48} && len(editor.navigation)==0)
            switch_editor_tab(editor,1)
            expect_preference_map(t,editor)
            testing.expect(t,!editor.group_by_file && editor.relation_depth==1 && active_relationship_filters(editor)=={.Call,.Type} &&
                           len(editor.navigation)==0 && !editor.persistence.workspace_dirty)
        }
    }

    @test
    parked_relationships_before_preview_and_project_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=preference_fixture(t,home)
        other:=e.join_path(home,"other")
        testing.expect(t,os.make_directory_all(other)==nil)
        first:=layout_test_open(t,home,root)
        open_preference_map(t,first)
        switch_view_mode(first,.Source)
        new_editor_tab(first)
        open_preference_map(t,first)
        testing.expect_value(t,save_editor_workspace(first),"")
        path:=editor_workspace_path(first)
        switch_test_close(first)
        // A current workspace can still contain stale per-bookmark fields.
        // Their contents must have no authority, even in parked modes.
        text:=report_test_text(t,path)
        modified,_:=strings.replace_all(text,`"relation_focus":`,`"options":{"include_tests":false,"depth":-1,"relationship_filters":64},"relation_focus":`)
        if !testing.expect(t,text!=modified && os.write_entire_file(path,modified)==nil) { return }
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        job:=a.index_job
        if !testing.expect(t,a.catalog==nil && len(a.tabs.items)==2 && !a.persistence.workspace_reset) { return }
        a.include_tests=true; a.include_dependencies=true; a.show_inactive=true
        catalog_visibility_changed(a)
        a.favorite_only=true; text_set(&a.filter_tag,"local")
        testing.expect_value(t,save_editor_workspace(a),"")
        expect_saved_preferences(t,a)
        thread.join(job.worker); service_index_job(a)
        testing.expect(t,a.catalog==&job.catalog && !a.persistence.workspace_dirty)
        expect_preference_map(t,a)
        switch_editor_tab(a,0); switch_view_mode(a,.Relationships)
        expect_preference_map(t,a)
        if !testing.expect(t,open_project_directory(a,other)) { return }
        testing.expect(t,!a.include_tests && !a.include_dependencies && !a.show_inactive && !a.favorite_only && a.filter_tag.length==0)
        if !testing.expect(t,open_project_directory(a,root)) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        expect_preference_map(t,a)
        switch_editor_tab(a,1)
        expect_preference_map(t,a)
        testing.expect(t,a.favorite_only && text_get(&a.filter_tag)=="local" && !a.persistence.workspace_dirty)
        expect_saved_preferences(t,a)
    }
}
