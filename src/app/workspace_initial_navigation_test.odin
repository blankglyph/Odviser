package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    initial_navigation_fixture :: proc(t:^testing.T,home:string) -> string {
        root:=persistence_fixture(t,home)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),
            "package main\nhelper :: proc() {}\nmain :: proc() { helper() }\n")==nil)
        return root
    }

    expect_initial_procedure :: proc(t:^testing.T,a:^Editor,name:string) {
        if !testing.expect(t,procedure_root_view(a) && visual_code_view_available(a) && len(a.view.nodes)==1) { return }
        entry:=selected_catalog_entry(a)
        if !testing.expect(t,entry!=nil && entry.name==name && entry.key==a.visual_code_root_key) { return }
        testing.expect(t,a.view.nodes[0].name==name && a.selected==a.view.nodes[0].id &&
                       same_path(entry.source.file,e.join_path(a.root,"main.odin")))
        switch_view_mode(a,.Source)
        testing.expect(t,a.source_view_content.available && strings.contains(a.source_view_content.text,e.cat(name," :: proc")))
        switch_view_mode(a,.VisualCode)
        testing.expect(t,procedure_root_view(a) && visual_code_view_available(a))
    }

    @test
    initial_navigation_autosave_and_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for explicit in ([]bool{false,true}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            other:=e.join_path(home,"other")
            testing.expect(t,os.make_directory_all(other)==nil)
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
            a.include_tests=true; a.persistence.workspace_dirty=true
            if explicit { save_workspace(a) }
            sync.atomic_store(&gate,true)
            if !testing.expect(t,open_project_directory(a,other) && !a.include_tests) { return }
            testing.expect(t,!os.exists(catalog_save_path(other)) && os.exists(catalog_save_path(root))==explicit)
            if explicit { check_catalog_export(t,root,"helper") }
            if !testing.expect(t,open_project_directory(a,root) && a.include_tests) { return }
            thread.join(a.index_job.worker); service_index_job(a)
            expect_initial_procedure(t,a,"helper")
            testing.expect(t,!a.persistence.workspace_dirty)
        }
    }

    @test
    parked_initial_navigation_and_deliberately_blank_tab :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
        a.source_tab=2
        a.tabs.request={kind=.New}; service_editor_tab_request(a)
        testing.expect(t,len(a.tabs.items)==2 && a.tabs.active==1 && a.view_mode==.Source)
        testing.expect_value(t,save_editor_on_leave(a),"")
        sync.atomic_store(&gate,true); thread.join(a.index_job.worker); service_index_job(a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            testing.expect(t,len(editor.tabs.items)==2 && editor.tabs.active==1 && editor.view_mode==.Source &&
                           !editor.source_view_content.available && !visual_code_view_available(editor))
            switch_editor_tab(editor,0)
            testing.expect(t,editor.source_tab==2)
            expect_initial_procedure(t,editor,"main")
            switch_editor_tab(editor,1)
            testing.expect(t,editor.view_mode==.Source && current_graph(editor)==nil && !editor.source_view_content.available)
        }
        // Closing the original tab leaves only the user's blank tab.
        close_editor_tab(b,0)
        testing.expect_value(t,save_editor_on_leave(b),"")
        c:=layout_test_open(t,home,root); defer switch_test_close(c)
        testing.expect(t,len(c.tabs.items)==1 && c.view_mode==.Source && !c.source_view_content.available && current_graph(c)==nil)
    }

    @test
    initial_navigation_yields_to_user_choices :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for mode in ([]View_Mode{.Source,.Relationships}) {
            home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
            file:=e.join_path(root,"chosen.odin")
            testing.expect(t,os.write_entire_file(file,"package main\nchosen :: 42\n")==nil)
            first:=switch_test_open(t,home,root)
            ensure_editor_tab(first)
            testing.expect_value(t,save_editor_workspace(first),"")
            switch_test_close(first)
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            gate:bool; hold_catalog_index(a,&gate)
            if !testing.expect(t,main_menu_enabled(a,.Source) && a.catalog==nil) { return }
            if mode==.Source { select_catalog_container(a,.File,file) }
            else { switch_view_mode(a,.Relationships); a.relation_depth=3; a.relationship_filters=e.Relationship_Filter{} }
            a.include_dependencies=true; a.persistence.workspace_dirty=true
            testing.expect_value(t,save_editor_workspace(a),"")
            sync.atomic_store(&gate,true); thread.join(a.index_job.worker); service_index_job(a)
            b:=layout_test_open(t,home,root); defer switch_test_close(b)
            for editor in ([]^Editor{a,b}) {
                testing.expect(t,editor.view_mode==mode && editor.include_dependencies && !editor.persistence.workspace_dirty)
                if mode==.Source {
                    testing.expect(t,editor.source_view_content.available && same_path(editor.source_location.file,file) &&
                                   strings.contains(editor.source_text,"chosen :: 42"))
                } else {
                    testing.expect(t,relation_view(editor) && editor.relation_depth==3 && package_relationship_view(editor) && active_relationship_filters(editor)=={.Import})
                }
            }
            if mode==.Source {
                testing.expect(t,os.remove(file)==nil)
                c:=layout_test_open(t,home,root); defer switch_test_close(c)
                testing.expect(t,c.view_mode==.Source && !c.source_view_content.available && c.persistence.workspace_source_skipped)
            }
        }
    }

    @test
    initial_navigation_failure_retry_and_empty_project :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        testing.expect(t,os.make_directory_all(e.metadata_dir(root))==nil)
        scope:=analysis_scope_path(root)
        testing.expect(t,os.write_entire_file(scope,"{")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        if !testing.expect(t,a.index_job==nil && a.catalog==nil) { return }
        a.include_tests=true; a.persistence.workspace_dirty=true
        testing.expect_value(t,save_editor_on_leave(a),"")
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,b.index_job==nil && b.include_tests && !b.persistence.workspace_dirty)
        testing.expect(t,os.remove(scope)==nil)
        refresh_index(b); thread.join(b.index_job.worker); service_index_job(b)
        expect_initial_procedure(t,b,"main")
        // A still-pending tab resolves against what exists at reopen time.
        testing.expect(t,os.remove(e.join_path(root,"main.odin"))==nil)
        c:=layout_test_open(t,home,root); defer switch_test_close(c)
        testing.expect(t,c.include_tests && c.catalog!=nil && len(c.catalog.entries)==0 && relation_view(c) &&
                       !visual_code_view_available(c) && !c.persistence.workspace_reset)
    }

    @test
    initial_navigation_deferred_type_preview :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package sample\nPoint :: struct { x, y: int }\n")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        ensure_editor_tab(a); a.source_tab=1; a.include_tests=true
        thread.join(a.index_job.worker)
        cache:=editor_index_cache_path(a)
        e.destroy_job(a.index_job)
        // Build the real cached preview and deferred syntax. After joining,
        // expose them to the editor as two separate publication events.
        a.index_job=e.start_job(.Index,root,a.project.config,cache_path=cache)
        job:=a.index_job; thread.join(job.worker)
        if !testing.expect(t,job.preview_ready && job.catalog.syntax_pending && len(job.syntax.files)>0) { return }
        job.finished=false
        service_index_job(a)
        testing.expect(t,a.catalog==&job.catalog && a.syntax_retry && current_graph(a)==nil)
        testing.expect_value(t,save_editor_workspace(a),"")
        job.finished=true
        service_index_job(a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            testing.expect(t,type_root_view(editor) && visual_code_view_available(editor) && editor.source_tab==1 &&
                           editor.include_tests && !editor.syntax_retry && len(editor.view.nodes)>0 && editor.view.nodes[0].name=="Point")
        }
    }

    @test
    early_save_before_initial_catalog_shutdown :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=initial_navigation_fixture(t,home)
        a:=switch_test_open(t,home,root)
        gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
        a.include_tests=true; a.persistence.workspace_dirty=true
        e.annotation(&a.project,"run").notes="before publication"; a.dirty=true
        job:=a.index_job
        for _ in 0..<2 {
            save_workspace(a)
            testing.expect(t,a.pending_catalog_root==root && a.index_job==job && a.catalog==nil &&
                           !a.dirty && !a.persistence.workspace_dirty && !os.exists(catalog_save_path(root)))
        }
        project,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && e.annotation(&project,"run").notes=="before publication")
        path:=editor_workspace_path(a)
        early:=report_test_text(t,path)
        testing.expect(t,strings.contains(early,"\"tests\": true"))
        sync.atomic_store(&gate,true); thread.join(job.worker)
        testing.expect_value(t,save_editor_on_leave(a),"")
        testing.expect(t,a.catalog==nil && a.pending_catalog_root=="")
        check_catalog_export(t,root,"main")
        cache:=editor_index_cache_path(a)
        switch_test_close(a)
        if os.exists(cache) { testing.expect(t,os.remove(cache)==nil) }
        // Both launches consume the same unresolved workspace, without a
        // post-index workspace write to fix it up.
        for warm in ([]bool{false,true}) {
            b:=switch_test_open(t,home,root); defer switch_test_close(b)
            b.canvas={0,0,800,600}
            testing.expect(t,b.include_tests && b.catalog==nil && !b.persistence.workspace_dirty)
            thread.join(b.index_job.worker)
            testing.expect(t,b.index_job.catalog.syntax_pending==warm)
            service_index_job(b)
            expect_initial_procedure(t,b,"main")
            testing.expect(t,b.include_tests && !b.persistence.workspace_dirty && report_test_text(t,path)==early)
        }
    }
}
