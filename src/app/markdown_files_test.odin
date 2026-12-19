package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    markdown_fixture :: proc(t:^testing.T) -> ^Editor {
        home:=test_project_path(t)
        root:=e.join_path(home,"project")
        testing.expect(t,os.make_directory_all(e.join_path(root,"docs"))==nil)
        testing.expect(t,os.make_directory_all(e.join_path(root,"build"))==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package demo\nreal :: 1\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"build","skip.md"),"skip")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"README.MD"),"# Home\n[Guide](docs/First%20steps.markdown#second-step)\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"docs","First steps.markdown"),
            "Guide\r\n=====\r\n~~~odin\r\n# Fake\r\npretend :: proc() {}\r\n~~~\r\n## Second **step**\r\n### Details\r\n[Source](../main.odin#L2)\r\n")==nil)
        a:=switch_test_open(t,home,root)
        index_cache_test_service(t,a); ensure_editor_tab(a)
        a.graph_workspace={280,180,800,600}
        return a
    }

    @test
    markdown_inventory_is_independent_of_analysis :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=markdown_fixture(t); defer switch_test_close(a)
        c:=a.catalog
        if !testing.expect(t,c!=nil && len(a.markdown_paths)==2) { return }
        testing.expect(t,c.file_count==1 && len(c.files)==1 && len(c.sources)==1 && len(c.diagnostics)==0)
        testing.expect(t,e.catalog_entry(c,e.cat(c.root,"::pretend"))==nil)
        for path in a.markdown_paths { testing.expect(t,path not_in c.navigation.files) }
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        text_set(&a.query,"Fsteps")
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        rows:=a.catalog_tree_cache.rows
        if !testing.expect(t,len(rows)==3 && rows[2].label=="First steps.markdown") { return }
        testing.expect(t,!rows[2].has_children && rows[2].entry_index== -1 && len(a.catalog_tree_cache.matches)==0)
        text_set(&a.query,"pretend")
        testing.expect(t,len(cached_catalog_tree(a,&a.catalog_filter_expanded,true))==0)
        text_set(&a.query,"")
        extra:=e.join_path(a.root,"added.md")
        testing.expect(t,os.write_entire_file(extra,"# New")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(a.root,"README.MD"),"### Changed")==nil)
        testing.expect_value(t,e.count_changed_sources(a.root,&c.analysis_settings,c.sources[:],verify_content=true),0)
        job:=a.index_job
        start_source_scan(a,c); thread.join(a.scan_job.worker)
        _=index_snapshot_current(a,job,false)
        testing.expect(t,a.index_job==job && a.catalog==c && len(a.markdown_paths)==3)
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        testing.expect(t,catalog_tree_path_key(.File,extra) in a.catalog_tree_cache.paths)
        testing.expect(t,os.remove(extra)==nil)
        testing.expect_value(t,e.count_changed_sources(a.root,&c.analysis_settings,c.sources[:],verify_content=true),0)
    }

    @test
    markdown_inventory_respects_project_boundaries_and_exclusions :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        root,library:=e.join_path(home,"root"),e.join_path(home,"library")
        hidden:=e.join_path(root,"hidden")
        for dir in ([]string{root,library,hidden}) {
            testing.expect(t,os.make_directory_all(dir)==nil)
            testing.expect(t,os.write_entire_file(e.join_path(dir,"Guide.MARKDOWN"),"# Guide")==nil)
        }
        excluded:=e.join_path(root,"exclude.md")
        testing.expect(t,os.write_entire_file(excluded,"# Excluded")==nil)
        config:=e.Config{exclusions={paths=[]string{hidden,excluded}}}
        append(&config.library_roots,library)
        job:=e.start_job(.Index,root,config,collect_markdown=true); defer e.destroy_job(job)
        thread.join(job.worker)
        if testing.expect_value(t,len(job.markdown_paths),1) {
            testing.expect(t,e.same_path(job.markdown_paths[0],e.join_path(root,"Guide.MARKDOWN")))
        }
        testing.expect(t,len(job.catalog.files)==0 && len(job.catalog.sources)==0 && len(job.catalog.entries)==0)
    }

    @test
    markdown_reader_links_outline_history_and_reload :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=markdown_fixture(t); defer switch_test_close(a)
        home:=e.join_path(a.root,"README.MD")
        rows:=cached_catalog_tree(a,&a.catalog_expanded,false)
        for row in rows { if row.label=="README.MD" { catalog_tree_select(a,row); break } }
        if !testing.expect(t,a.view_mode==.Source && a.source_view_content.available && !a.markdown_raw) { return }
        for invalid in ([]string{"https://example.com","file:///tmp/file.md","../outside.md","/etc/passwd","%2e%2e/private.md",
                                  "build/skip.md","other.txt","docs/%00.md","\\\\host\\file.md"}) {
            file,_:=markdown_destination(a,invalid)
            testing.expect(t,file=="",invalid)
        }
        draw :: proc(a:^Editor) { source_view_ui(a,false) }
        testing.expect(t,memory_overview_click_text(a,draw,"Guide",true))
        if !testing.expect(t,strings.has_suffix(a.source_view_content.file,"First steps.markdown") && len(a.source_outline.symbols)==3,a.status) { return }
        testing.expect(t,a.source_outline.selected==2 && a.source_view_target_line==7)
        testing.expect(t,a.source_outline.symbols[2].parent==1 && a.source_outline.symbols[1].name=="Second step")
        testing.expect(t,selected_documentation_target(a).key=="" && !source_memory_available(a))
        a.source_outline.symbols[0].collapsed=true
        testing.expect_value(t,len(source_outline_visible(&a.source_outline)),1)
        source_outline_jump(a,2)
        testing.expect_value(t,len(source_outline_visible(&a.source_outline)),3)
        testing.expect(t,len(a.markdown.fences)==1 && len(a.markdown.fences[0].colors)>0)
        for spans in a.source_view_highlights { for span in spans { testing.expect(t,span.kind==.Text && span.token_offset==0) } }
        markdown_switch_mode(a,true)
        ui.get_container(&a.ui,"Source view").scroll={0,64}
        source_history_record(a,{0,64})
        source_history_move(a,-1)
        testing.expect(t,same_path(a.source_view_content.file,home) && !a.markdown_raw)
        source_history_move(a,1)
        testing.expect(t,a.markdown_raw && a.source_outline.selected==3 && ui.get_container(&a.ui,"Source view").scroll.y==64)
        markdown_switch_mode(a,false)
        follow_markdown_link(a,"../main.odin#L2",true)
        testing.expect(t,len(a.tabs.items)==2 && strings.has_suffix(a.source_view_content.file,"main.odin") && a.source_view_target_line==2)
        switch_editor_tab(a,0)
        testing.expect(t,strings.has_suffix(a.source_view_content.file,"First steps.markdown"))
        original:=a.index_job
        testing.expect(t,os.write_entire_file(a.source_view_content.file,"# Updated\n")==nil)
        reload_markdown(a)
        testing.expect(t,a.source_text=="# Updated\n" && len(a.source_outline.symbols)==1 && a.index_job==original)
        markdown_switch_mode(a,true)
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=workspace_source_open(t,a.local_root,a.root); defer switch_test_close(b)
        testing.expect(t,b.source_view_content.text=="# Updated\n" && b.markdown_raw)
    }
}
