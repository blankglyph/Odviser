package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    preview_test_draw :: proc(t:^testing.T,a:^Editor) {
        for a.catalog==nil && a.index_job!=nil && e.job_git_ignore(a.index_job)==nil && !e.job_done(a.index_job) { thread.yield() }
        for i in 0..<16 {
            ui.begin(&a.ui,now=f64(i))
            catalog_panel(a,800)
            ui.end(&a.ui)
            if a.catalog_tree_cache.preview.worker==nil { return }
            thread.join(a.catalog_tree_cache.preview.worker)
        }
        testing.expect(t,false,"Explorer did not settle")
    }

    preview_test_row :: proc(t:^testing.T,a:^Editor,path:string) -> Catalog_Tree_Row {
        for row in a.catalog_tree_cache.rows { if catalog_tree_item_path(row)==path { return row } }
        testing.expect(t,false,path)
        return {}
    }

    @test
    explorer_before_publication :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        folder:=e.join_path(root,"docs"); child:=e.join_path(folder,"nested"); build:=e.join_path(root,"build")
        for path in ([]string{child,build}) { testing.expect(t,os.make_directory_all(path)==nil) }
        file:=e.join_path(folder,"sample.odin"); md:=e.join_path(child,"Guide.md")
        testing.expect(t,os.write_entire_file(file,"package docs\nselected :: 42\n")==nil)
        testing.expect(t,os.write_entire_file(md,"# Guide")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"test.c"),"int test;")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main_test.odin"),"package sample")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
        a.catalog_filters_open=true
        preview_test_draw(t,a)
        testing.expect(t,map_test_text(a,"main.odin") && map_test_text(a,"Exclude test files from analysis"))
        testing.expect(t,!map_test_text(a,"sample.odin") && !map_test_text(a,"main_test.odin") && !map_test_text(a,"build"))
        testing.expect(t,map_test_text(a,"test.c") && a.catalog==nil && !e.job_preview_ready(a.index_job))
        item:=preview_test_row(t,a,folder)
        testing.expect(t,item.has_children && !item.expanded && item.entry_index<0)
        catalog_tree_select(a,item)
        preview_test_draw(t,a)
        node:=directory_node(a)
        testing.expect(t,node!=nil && node.visible_count==2 && !map_test_text(a,"sample.odin"))
        toggle_catalog_tree_branch(&a.catalog_expanded,item)
        preview_test_draw(t,a)
        catalog_tree_select(a,preview_test_row(t,a,file))
        testing.expect(t,a.source_view_content.whole_file && strings.contains(a.source_text,"selected") && a.catalog==nil)
        text_set(&a.query,"guide")
        preview_test_draw(t,a)
        testing.expect(t,map_test_text(a,"Guide.md") && !map_test_text(a,"sample.odin"))
        request_explorer_tab(a,catalog_tree_selection(a,preview_test_row(t,a,md)))
        service_editor_tab_request(a)
        testing.expect(t,a.tabs.active==1 && a.source_text=="# Guide")
        a.tabs.request={kind=.Select,index=0}; service_editor_tab_request(a)
        testing.expect(t,a.tabs.active==0 && a.source_location.file==file)
        text_set(&a.query,"")
        sync.atomic_store(&gate,true); thread.join(a.index_job.worker); service_index_job(a)
        preview_test_draw(t,a)
        testing.expect(t,a.catalog!=nil && a.source_location.file==file && map_test_text(a,"sample.odin"))
        testing.expect(t,preview_test_row(t,a,file).has_children)
    }

    @test
    explorer_preview_filename_search_handoff :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for scenario in ([]struct{cached:bool,query:string}{{false,"rare_spice"},{true,"rare_spice"},{false,"helper"}}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            file:=e.join_path(root,"rare_spice.odin")
            testing.expect(t,os.write_entire_file(file,"package sample\nquux :: 43\n")==nil)
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
            if scenario.cached {
                e.destroy_syntax_store(&a.syntax_store)
                cache:=e.index_cache_path(a.root)
                _=e.build_catalog(a.root,&a.index_job.config,cache_path=cache)
                a.index_job.cache_path=cache
                a.index_job.syntax_store=&a.syntax_store
            }
            // The filename matches in the preview. No declaration matches
            // after publication, so the file needs an active-row reveal.
            text_set(&a.query,"rare_spice")
            preview_test_draw(t,a)
            row:=preview_test_row(t,a,file)
            catalog_tree_browse(a,row); catalog_tree_select(a,row)
            text_set(&a.query,scenario.query)
            visible:=scenario.query=="rare_spice"
            preview_test_draw(t,a)
            testing.expect(t,a.catalog==nil && a.source_location.file==file && map_test_text(a,"rare_spice.odin")==visible)
            sync.atomic_store(&gate,true); thread.join(a.index_job.worker); service_index_job(a)
            preview_test_draw(t,a)
            testing.expect(t,a.catalog!=nil && a.catalog.syntax_pending==scenario.cached)
            testing.expect(t,a.source_location.file==file && strings.contains(a.source_text,"quux"))
            testing.expect_value(t,text_get(&a.query),scenario.query)
            testing.expect(t,map_test_text(a,"rare_spice.odin")==visible && map_test_text(a,"main.odin")!=visible)
        }
    }

    @test
    explorer_preview_c_test_filters :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        for name in ([]string{"tiny_test.c","tiny_test.h","tiny.h"}) {
            testing.expect(t,os.write_entire_file(e.join_path(root,name),"int addition(void);")==nil)
        }
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
        a.include_tests=false
        preview_test_draw(t,a)
        testing.expect(t,!map_test_text(a,"tiny_test.c") && !map_test_text(a,"tiny_test.h") && map_test_text(a,"tiny.h"))
        a.include_tests=true
        preview_test_draw(t,a)
        testing.expect(t,map_test_text(a,"tiny_test.c") && map_test_text(a,"tiny_test.h"))
        set_analysis_exclusion(a,"",true)
        if !testing.expect(t,a.index_job.config.exclusions.tests) { return }
        preview_test_draw(t,a)
        testing.expect(t,preview_test_row(t,a,e.join_path(root,"tiny_test.c")).exclusion==.Tests)
        testing.expect(t,preview_test_row(t,a,e.join_path(root,"tiny_test.h")).exclusion==.Tests)
        testing.expect(t,preview_test_row(t,a,e.join_path(root,"tiny.h")).exclusion==.None)
        thread.join(a.index_job.worker); service_index_job(a)
        preview_test_draw(t,a)
        testing.expect(t,a.catalog!=nil && !map_test_text(a,"tiny_test.c") && !map_test_text(a,"tiny_test.h"))
    }

    @test
    explorer_git_ignore_during_index :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        catalog:=e.Catalog{root=root}
        inputs:=e.C_Inputs{catalog=&catalog}
        probes:=e.c_probes(&inputs)
        if e.c_tool(&probes,"git")=="" { return }
        folder:=e.join_path(root,"generated")
        hidden:=e.join_path(folder,"auto.odin")
        testing.expect(t,os.make_directory_all(folder)==nil)
        testing.expect(t,os.write_entire_file(hidden,"package generated\nvalue :: 42\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,".gitignore"),"generated/\n")==nil)
        a:=switch_test_open(t,home,root)
        gate:bool; hold_catalog_index(a,&gate)
        a.catalog_filters_open=true
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.Directory,folder),true)
        preview_test_draw(t,a)
        testing.expect(t,map_test_text(a,"Include Git-ignored files") && !map_test_text(a,"generated"))
        testing.expect(t,!e.job_preview_ready(a.index_job) && !os.exists(e.join_path(root,".git")))
        set_analysis_exclusion(a,"",true,.Include_Git_Ignored)
        preview_test_draw(t,a)
        testing.expect(t,a.catalog==nil && map_test_text(a,"auto.odin"))
        set_analysis_exclusion(a,hidden,true)
        set_analysis_exclusion(a,"",true)
        set_analysis_exclusion(a,"",false,.Include_Git_Ignored)
        preview_test_draw(t,a)
        testing.expect(t,!map_test_text(a,"generated") && !map_test_text(a,"auto.odin"))
        set_analysis_exclusion(a,"",true,.Include_Git_Ignored)
        preview_test_draw(t,a)
        testing.expect(t,preview_test_row(t,a,hidden).exclusion==.Path)
        switch_test_close(a)
        a=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a)
        if !testing.expect(t,a.catalog!=nil) { return }
        scope:=a.catalog.analysis_settings.exclusions
        testing.expect(t,scope.include_git_ignored && scope.tests && len(scope.paths)==1 && a.catalog.file_count==1)
        set_analysis_exclusion(a,hidden,false)
        await_reindexed_memory(t,a)
        testing.expect_value(t,a.catalog.file_count,2)
        set_analysis_exclusion(a,"",false,.Include_Git_Ignored)
        await_reindexed_memory(t,a)
        testing.expect_value(t,a.catalog.file_count,1)
        testing.expect(t,!os.exists(e.join_path(root,".git")))
    }

    @test
    explorer_git_ignore_refresh :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        rules:=e.join_path(root,".gitignore")
        testing.expect(t,os.write_entire_file(rules,"# No ignored files\n")==nil)
        testing.expect(t,os.make_directory_all(e.join_path(root,"notes"))==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"notes","guide.md"),"# Guide")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a)
        if a.catalog==nil || a.catalog.git_ignore.unavailable { return }
        testing.expect_value(t,len(a.markdown_paths),1)
        testing.expect(t,os.write_entire_file(rules,"notes/\n")==nil)
        start_source_scan(a,a.catalog); thread.join(a.scan_job.worker)
        testing.expect_value(t,a.scan_job.changed_sources,0)
        testing.expect(t,!index_snapshot_current(a,a.index_job,false) && a.catalog==nil)
        await_reindexed_memory(t,a)
        preview_test_draw(t,a)
        testing.expect(t,len(a.markdown_paths)==0 && !map_test_text(a,"notes"))
    }

    @test
    explorer_warns_when_git_query_fails :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        testing.expect(t,os.write_entire_file(e.join_path(root,".git"),"gitdir: missing\n")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        a.catalog_filters_open=true
        preview_test_draw(t,a)
        testing.expect(t,map_test_text(a,"Git ignore rules",false) && map_test_text(a,"main.odin"))
    }

    @test
    explorer_change_scope_during_index :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        folder:=e.join_path(root,"archive"); file:=e.join_path(folder,"old.odin")
        testing.expect(t,os.make_directory_all(folder)==nil)
        testing.expect(t,os.write_entire_file(file,"package archive\nold :: 1")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        gate:bool; hold_catalog_index(a,&gate); ensure_editor_tab(a)
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.Directory,folder),true)
        preview_test_draw(t,a)
        catalog_tree_select(a,preview_test_row(t,a,file))
        a.explorer_context_path=folder; a.explorer_context_kind=.Directory
        check_menu :: proc(t:^testing.T,a:^Editor,label:string,enabled:bool) {
            for action in explorer_menu_items(a,true) {
                if action.action==.Analysis { testing.expect(t,action.enabled==enabled && action.label==label); return }
            }
            testing.expect(t,false,"Missing analysis menu item")
        }
        check_menu(t,a,"Exclude from analysis",true)
        a.protected_project=true; check_menu(t,a,"Exclude from analysis",false); a.protected_project=false
        set_analysis_exclusion(a,folder,true)
        preview_test_draw(t,a)
        item:=preview_test_row(t,a,folder)
        testing.expect(t,item.exclusion==.Path && !item.has_children && !map_test_text(a,"old.odin"))
        testing.expect(t,a.source_outline.excluded && a.source_location.file==file && strings.contains(a.source_text,"old"))
        check_menu(t,a,"Include in analysis",true)
        set_analysis_exclusion(a,folder,false)
        set_analysis_exclusion(a,file,true)
        set_analysis_exclusion(a,"",true)
        a.explorer_context_path=file; a.explorer_context_kind=.File
        check_menu(t,a,"Include in analysis",true)
        preview_test_draw(t,a)
        testing.expect(t,preview_test_row(t,a,file).exclusion==.Path && a.index_job.config.exclusions.tests)
        disk,err:=read_analysis_scope(root,{})
        testing.expect(t,err=="" && disk.tests && len(disk.paths)==1 && disk.paths[0]=="./archive/old.odin")
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.catalog!=nil && a.catalog.file_count==1 && a.source_outline.excluded)
    }

    @test
    explorer_restarts_while_cache_save_is_blocked :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:^Editor
        defer if a!=nil { switch_test_close(a) }
        {
            sync.mutex_lock(&e.index_writer_mutex); defer sync.mutex_unlock(&e.index_writer_mutex)
            path:string
            a,path=handoff_fixture(t)
            previous:=a.index_job
            for !e.job_preview_ready(previous) { thread.yield() }
            if !testing.expect(t,!e.job_done(previous)) { return }
            // Deliberately hold publication on the UI side as well. Neither
            // cancellation nor a second change may wait for the cache lock.
            set_analysis_exclusion(a,path,true)
            set_analysis_exclusion(a,"",true)
            preview_test_draw(t,a)
            testing.expect(t,e.is_stopping(previous) && !e.job_done(a.index_job))
            testing.expect(t,preview_test_row(t,a,path).exclusion==.Path)
        }
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.catalog!=nil && a.catalog.file_count==0 && a.catalog.analysis_settings.exclusions.tests)
    }

    @test
    explorer_during_workspace_restore :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=asm_test_project(t,home)
        first:=layout_test_open(t,home,root)
        ensure_editor_tab(first); select_catalog_container(first,.File,e.join_path(root,"main.odin"))
        testing.expect_value(t,save_editor_workspace(first),"")
        switch_test_close(first)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        gate:bool; hold_catalog_index(a,&gate)
        a.index_job.index_asm=true
        arch:=e.join_path(root,"arch"); asm_file:=e.join_path(arch,"cpu.asm")
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.Directory,arch),true)
        preview_test_draw(t,a)
        catalog_tree_select(a,preview_test_row(t,a,asm_file)); service_editor_tab_request(a)
        testing.expect(t,a.source_location.file==asm_file && a.awaiting_index && a.tabs.active==1)
        a.source_view_reset_scroll=false
        sync.atomic_store(&gate,true); thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.catalog!=nil && a.source_location.file==asm_file && !a.awaiting_index && !a.source_view_reset_scroll)
        testing.expect(t,len(a.source_outline.symbols)>0)
        switch_editor_tab(a,0)
        testing.expect(t,a.source_location.file==e.join_path(root,"main.odin"))
    }
}
