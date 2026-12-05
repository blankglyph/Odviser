package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    expect_refresh_source :: proc(t:^testing.T,a:^Editor,name:string) {
        entry:=selected_catalog_entry(a)
        testing.expect(t,a.view_mode==.Source && a.source_view_content.available &&
            strings.contains(a.source_view_content.text,e.cat(name," :: proc")) &&
            entry!=nil && entry.name==name && view_selection_entry(a,current_view_selection(a))==entry &&
            visual_code_view_available(a))
    }

    @test
    refresh_save_before_install :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for mode in ([]View_Mode{.VisualCode,.Relationships,.Source}) {
            home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            file:=e.join_path(root,"main.odin")
            if mode==.Source { select_catalog_container(a,.File,file) }
            else {
                switch_view_mode(a,mode)
                a.view.pan={71,82}; a.view.zoom=.75
            }
            testing.expect_value(t,save_editor_workspace(a),"")
            refresh_index(a)
            thread.join(a.index_job.worker)
            testing.expect(t,a.catalog==nil)
            testing.expect_value(t,save_editor_on_leave(a),"")
            b:=layout_test_open(t,home,root); defer switch_test_close(b)
            testing.expect(t,b.view_mode==mode && !b.persistence.workspace_reset)
            if mode==.Source {
                testing.expect(t,b.source_view_content.whole_file && same_path(b.source_view_content.file,file) &&
                               strings.contains(b.source_view_content.text,"helper :: proc"))
            } else {
                testing.expect(t,b.viewing && b.view.pan=={71,82} && b.view.zoom==.75)
                if mode==.VisualCode { expect_initial_procedure(t,b,"main") }
                else { testing.expect(t,relation_view(b) && strings.has_suffix(b.relation_focus,"::main")) }
            }
        }
    }

    @test
    refresh_declaration_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        switch_view_mode(a,.Source)
        expect_refresh_source(t,a,"main")
        testing.expect_value(t,save_editor_workspace(a),"")
        main_menu_run(a,.Refresh)
        thread.join(a.index_job.worker); await_reindexed_memory(t,a)
        expect_refresh_source(t,a,"main")
        testing.expect_value(t,save_editor_on_leave(a),"")
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        expect_refresh_source(t,b,"main")
    }

    @test
    refresh_changed_or_missing_declaration :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for change in ([]string{"rename","delete","ambiguous"}) {
            home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
            file:=e.join_path(root,"main.odin")
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            switch_view_mode(a,.Source)
            testing.expect(t,os.write_entire_file(file,"package main\n// shifted\nmain :: proc() { value := 902 }\n")==nil)
            refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
            expect_refresh_source(t,a,"main")
            testing.expect(t,strings.contains(a.source_view_content.text,"902"))
            if change=="delete" { testing.expect(t,os.remove(file)==nil) }
            else if change=="rename" { testing.expect(t,os.write_entire_file(file,"package main\nother :: proc() {}\n")==nil) }
            else {
                testing.expect(t,os.write_entire_file(file,"package main\nmain :: proc() {}\nmain :: proc() {}\n")==nil)
            }
            refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
            testing.expect(t,a.view_mode==.Source && selected_catalog_entry(a)==nil && !visual_code_view_available(a))
            testing.expect(t,!strings.contains(a.source_view_content.text,"902"))
            if change=="delete" { testing.expect(t,!a.source_view_content.available && a.persistence.workspace_source_skipped) }
            else { testing.expect(t,a.source_view_content.available && a.source_view_content.whole_file) }
        }
    }

    @test
    refresh_pending_tabs_and_user_navigation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        chosen:=e.join_path(root,"chosen.odin")
        testing.expect(t,os.write_entire_file(chosen,"package main\nchosen :: 42\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.view.pan={121,99}
        refresh_index(a); gate:bool; hold_catalog_index(a,&gate)
        switch_view_mode(a,.Source)
        testing.expect_value(t,save_editor_workspace(a),"")
        // Cancel a suspended replacement, then park the still-pending tab.
        refresh_index(a); hold_catalog_index(a,&gate)
        new_editor_tab(a)
        select_catalog_container(a,.File,chosen)
        new_editor_tab(a)
        testing.expect_value(t,save_editor_workspace(a),"")
        sync.atomic_store(&gate,true); thread.join(a.index_job.worker); service_index_job(a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            if !testing.expect(t,len(editor.tabs.items)==3 && editor.tabs.active==2) { return }
            testing.expect(t,editor.view_mode==.Source && !editor.source_view_content.available && current_graph(editor)==nil)
            switch_editor_tab(editor,0); expect_refresh_source(t,editor,"main")
            switch_view_mode(editor,.VisualCode)
            testing.expect(t,procedure_root_view(editor) && editor.view.pan=={121,99})
            switch_editor_tab(editor,1)
            testing.expect(t,strings.contains(editor.source_view_content.text,"chosen :: 42"))
        }
        switch_editor_tab(a,0)
        refresh_index(a)
        select_catalog_container(a,.File,chosen)
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.view_mode==.Source && strings.contains(a.source_view_content.text,"chosen :: 42"))
        testing.expect_value(t,save_editor_on_leave(a),"")
        c:=layout_test_open(t,home,root); defer switch_test_close(c)
        testing.expect(t,c.tabs.active==0 && strings.contains(c.source_view_content.text,"chosen :: 42"))
    }

    @test
    refresh_parked_tabs_rebind_on_activation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.view.pan={42,37}
        new_editor_tab(a)
        helper:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::helper"))
        if !testing.expect(t,helper!=nil) { return }
        a.preferred_view_mode=.Source
        _=apply_declaration_selection_mode(a,helper)
        new_editor_tab(a)
        file:=e.join_path(root,"main.odin")
        select_catalog_container(a,.File,file)
        testing.expect(t,os.write_entire_file(file,"package main\n// shifted\nhelper :: proc() { n := 515 }\nmain :: proc() { helper() }\n")==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        testing.expect_value(t,save_editor_on_leave(a),"")
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            testing.expect(t,editor.source_view_content.whole_file && strings.contains(editor.source_text,"515"))
            switch_editor_tab(editor,1); expect_refresh_source(t,editor,"helper")
            testing.expect(t,strings.contains(editor.source_view_content.text,"515"))
            switch_editor_tab(editor,0)
            entry:=selected_catalog_entry(editor)
            testing.expect(t,procedure_root_view(editor) && editor.view.pan=={42,37} &&
                           entry!=nil && entry.name=="main" && editor.visual_code_root_source==entry.source)
        }
    }

    @test
    refresh_retry_export_and_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        switch_view_mode(a,.Source)
        scope:=analysis_scope_path(root)
        testing.expect(t,os.write_entire_file(scope,"{")==nil)
        refresh_index(a)
        testing.expect(t,a.catalog==nil && a.index_job==nil)
        testing.expect_value(t,save_editor_on_leave(a),"")
        testing.expect(t,os.remove(scope)==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        expect_refresh_source(t,a,"main")
        other:=e.join_path(home,"other")
        testing.expect(t,os.make_directory_all(other)==nil)
        refresh_index(a); gate:bool; hold_catalog_index(a,&gate)
        a.include_tests=true; a.persistence.workspace_dirty=true
        save_workspace(a); save_workspace(a)
        testing.expect(t,a.pending_catalog_root==root && !a.persistence.workspace_dirty && a.catalog==nil)
        early:=report_test_text(t,editor_workspace_path(a))
        testing.expect(t,strings.contains(early,"./main.odin") && strings.contains(early,"::main"))
        sync.atomic_store(&gate,true); thread.join(a.index_job.worker)
        if !testing.expect(t,open_project_directory(a,other)) { return }
        check_catalog_export(t,root,"main")
        testing.expect(t,!os.exists(catalog_save_path(other)) && !a.include_tests)
        cache:=e.index_cache_path(root)
        if os.exists(cache) { testing.expect(t,os.remove(cache)==nil) }
        for warm in ([]bool{false,true}) {
            b:=switch_test_open(t,home,root); defer switch_test_close(b)
            thread.join(b.index_job.worker)
            testing.expect(t,b.index_job.catalog.syntax_pending==warm)
            service_index_job(b)
            expect_refresh_source(t,b,"main")
            testing.expect(t,b.include_tests && !b.persistence.workspace_dirty)
        }
    }

    @test
    refresh_body_deferred_syntax_and_caller :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.view.pan={23,56}
        enter_source_procedure(a,&a.view,selected_catalog_entry(a))
        if !testing.expect(t,len(a.navigation)==1 && len(a.view.nodes)>0) { return }
        a.view.pan={61,80}; a.view.zoom=.65
        refresh_index(a)
        e.destroy_job(a.index_job)
        a.index_job=e.start_job(.Index,root,a.project.config,cache_path=editor_index_cache_path(a))
        job:=a.index_job; thread.join(job.worker)
        if !testing.expect(t,job.catalog.syntax_pending && len(job.syntax.files)>0) { return }
        job.finished=false
        service_index_job(a)
        testing.expect(t,a.catalog!=nil && current_graph(a)==nil)
        testing.expect_value(t,save_editor_workspace(a),"")
        job.finished=true; service_index_job(a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            testing.expect(t,editor.viewing && strings.has_suffix(editor.body_entry_key,"::main") &&
                           editor.view.pan=={61,80} && editor.view.zoom==.65 && len(editor.navigation)==1)
            go_parent(editor)
            testing.expect(t,procedure_root_view(editor) && editor.view.pan=={23,56})
        }
    }
}
