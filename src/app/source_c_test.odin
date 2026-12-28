package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    mixed_test_project :: proc(t:^testing.T,home:string) -> string {
        root:=persistence_fixture(t,home)
        for dir in ([]string{"a","b","symbols"}) { testing.expect(t,os.make_directory_all(e.join_path(root,dir))==nil) }
        for name in ([]string{"main.odin","symbols/names.odin","api.h","a/unit.c","b/unit.c"}) {
            bytes,err:=os.read_entire_file(e.join_path("tests/fixtures/foreign_c",name),context.allocator)
            testing.expect(t,err==nil && os.write_entire_file(e.join_path(root,name),bytes)==nil)
        }
        return root
    }

    mixed_test_ready :: proc(t:^testing.T,a:^Editor) -> bool {
        if !testing.expect(t,a.catalog!=nil && a.catalog.c_index!=nil) { return false }
        idx:=a.catalog.c_index
        if idx.compiler=="" && !#config(ODVISER_REQUIRE_LIBCLANG,false) {
            testing.expect(t,len(idx.diagnostics)>0 && strings.contains(idx.diagnostics[0].message,"libclang"))
            testing.expect(t,e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::main"))!=nil)
            return false
        }
        return testing.expectf(t,!idx.incomplete && len(idx.navigation.files)==3,"Expected two C files and their shared header, got %d: %v",len(idx.navigation.files),idx.diagnostics[:])
    }

    mixed_test_link :: proc(t:^testing.T,a:^Editor,text:string) -> Source_Definition {
        content:=a.source_view_content
        at:=strings.index(content.text,text)
        targets:=make(map[int]Source_Definition)
        build_source_links(a.catalog,content,&targets)
        d,found:=targets[at+content.first_offset]
        clickable:=false
        for line in a.source_view_highlights { for span in line {
            if span.token_offset==at+1 { clickable=true }
        } }
        testing.expectf(t,at>=0 && found && clickable,"No link at %s in %s (offset %d)",text,content.file,at)
        return d
    }

    // Drive the real Source hit testing with fixed-width glyphs. No native
    // window or font is needed for the mouse and Ctrl+click paths.
    mixed_test_token_click :: proc(t:^testing.T,a:^Editor,text:string,ctrl:=false) {
        a.graph_workspace={0,0,800,650}
        offset:=strings.index(a.source_view_content.text,text)
        x,y:= -1,-1
        for line,i in a.source_view_highlights {
            for &span in line {
                span.x=f32(span.start*7); span.width=f32((span.end-span.start)*7)
                if span.token_offset==offset+1 { x=int(span.x); y=i*int(SOURCE_VIEW_LINE_HEIGHT) }
            }
        }
        if !testing.expect(t,x>=0 && y>=0) { return }
        frame :: proc(a:^Editor) { ui.begin(&a.ui); source_view_ui(a); ui.end(&a.ui) }
        frame(a); frame(a)
        box:=ui.get_container(&a.ui,"Source view")
        px:=box.body.x+60+a.ui.style.padding+i32(x)+2-box.scroll.x
        py:=box.body.y+a.ui.style.padding+i32(y)+3-box.scroll.y
        if ctrl { ui.input_key_down(&a.ui,.CTRL) }
        ui.input_mouse_down(&a.ui,px,py,.LEFT)
        ui.input_mouse_up(&a.ui,px,py,.LEFT)
        frame(a)
        if ctrl { ui.input_key_up(&a.ui,.CTRL) }
        service_editor_tab_request(a)
    }

    mixed_test_actions :: proc(a:^Editor) {
        ctx:=&a.ui
        ui.begin(ctx)
        _=ui.begin_window(ctx,"C actions",{0,0,350,350},{.NO_TITLE,.NO_SCROLL})
        source_language_actions(a)
        ui.end_window(ctx); ui.end(ctx)
    }

    mixed_test_click :: proc(t:^testing.T,a:^Editor,label:string) {
        mixed_test_actions(a)
        for cmd in a.ui.commands {
            text,ok:=cmd.variant.(ui.Command_Text)
            if !ok || text.str!=label { continue }
            ui.input_mouse_down(&a.ui,text.pos.x+2,text.pos.y+2,.LEFT)
            ui.input_mouse_up(&a.ui,text.pos.x+2,text.pos.y+2,.LEFT)
            mixed_test_actions(a)
            service_editor_tab_request(a)
            return
        }
        testing.expectf(t,false,"Missing action %s",label)
    }

    @test
    source_links_cross_odin_and_c_in_both_directions :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=mixed_test_project(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !mixed_test_ready(t,a) { return }
        a.preferred_view_mode=.Source
        main:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::main"))
        select_catalog_declaration(a,main)
        a.definition_links_enabled=true
        binding:=mixed_test_link(t,a,"run(41)")
        testing.expect(t,binding.language==.Odin && binding.name=="run")
        mixed_test_token_click(t,a,"run(41)")
        if !testing.expect(t,a.source_location==binding.source) { return }
        source_history_record(a,{})
        mixed_test_actions(a)
        testing.expect(t,map_test_text(a,"Open C definition") && map_test_text(a,"Open C declaration"))
        definition:=mixed_test_link(t,a,"run :: proc")
        testing.expect(t,definition.language==.C && definition.name=="api_run")
        mixed_test_click(t,a,"Open C declaration")
        testing.expect(t,strings.has_suffix(a.source_view_content.file,"api.h") && len(a.source_outline.symbols)==2)
        header_dest:=mixed_test_link(t,a,"api_run(int")
        testing.expect(t,header_dest.source==definition.source)
        mixed_test_token_click(t,a,"api_run(int")
        testing.expect(t,a.source_location==definition.source && a.source_outline.selected==2 && !visual_code_view_available(a))
        source_history_record(a,{})
        step:=mixed_test_link(t,a,"step(x)")
        testing.expect(t,step.language==.C && step.source.file==definition.source.file && step.source.line==3)
        report:=mixed_test_link(t,a,"odin_report(x)")
        testing.expect(t,report.language==.Odin && report.name=="report" && strings.has_suffix(report.source.file,"main.odin"))
        mixed_test_token_click(t,a,"odin_report(x)")
        testing.expect(t,a.source_location==report.source && a.source_outline.selected>0)
        source_history_record(a,{})
        source_history_move(a,-1)
        testing.expect(t,a.source_location==definition.source && a.source_outline.selected==2 && a.catalog_reveal_workspace)
        source_history_move(a,1)
        testing.expect(t,a.source_location==report.source)
        source_history_move(a,-1)
        mixed_test_click(t,a,"Show Odin bindings")
        mixed_test_click(t,a,"demo.alternate")
        testing.expect(t,strings.has_suffix(a.source_view_content.file,"main.odin") && a.source_view_target_line==11)
        mixed_test_click(t,a,"Open C definition")
        testing.expect(t,a.source_location==definition.source)
        mixed_test_token_click(t,a,"odin_report(x)",ctrl=true)
        testing.expect(t,len(a.tabs.items)==2 && a.tabs.active==1 && a.source_location==report.source)
        switch_editor_tab(a,0)
        testing.expect(t,a.source_location==definition.source && a.source_view_content.whole_file)
    }

    @test
    c_explorer_search_tabs_and_stale_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=mixed_test_project(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !mixed_test_ready(t,a) { return }
        select_catalog_container(a,.File,e.join_path(root,"b/unit.c"))
        local:=mixed_test_link(t,a,"step(x)")
        testing.expect(t,local.language==.C && same_path(local.source.file,a.source_view_content.file))
        indirect:=make(map[int]Source_Definition)
        build_source_links(a.catalog,a.source_view_content,&indirect)
        testing.expect(t,strings.index(a.source_view_content.text,"callback(x)") not_in indirect)
        text_set(&a.query,"API_RUN")
        rows:=cached_catalog_tree(a,&a.catalog_filter_expanded,true)
        sites:=0
        selection:View_Selection
        for item in rows {
            if item.language!=.C { continue }
            testing.expect_value(t,item.label,"api_run")
            sites+=1
            if strings.has_suffix(item.source_file,"unit.c") { selection=catalog_tree_selection(a,item) }
        }
        if !testing.expect(t,sites==2 && selection.kind==.Container) { return }
        a.explorer_context_kind=.File; a.explorer_context_path=selection.path; a.explorer_context_selection=selection
        for item in explorer_menu_items(a,false) { testing.expect(t,item.action!=.Create) }
        request_explorer_tab(a,selection)
        service_editor_tab_request(a)
        if !testing.expect(t,a.view_mode==.Source && a.source_outline.selected==2 && len(a.tabs.items)==2) { return }
        testing.expect(t,!visual_code_view_available(a) && !relationships_view_available(a))
        text_set(&a.query,"nothing-here")
        active:=catalog_workspace_selection(a)
        rows=cached_catalog_tree(a,&a.catalog_filter_expanded,true,active,&a.catalog_filter_expanded)
        revealed:=false
        for item in rows { if catalog_workspace_row(a,item,active) { revealed=true } }
        testing.expect(t,revealed && a.catalog_tree_cache.foreign_count==0)
        report:=mixed_test_link(t,a,"odin_report(x)")
        stale:=a.source_view_content
        stale.text=e.cat("// moved\n",stale.text)
        links:=make(map[int]Source_Definition)
        build_source_links(a.catalog,stale,&links)
        testing.expect_value(t,len(links),0)
        testing.expect(t,os.write_entire_file(report.source.file,"package demo\nnew_name :: proc() {}\n")==nil)
        a.tabs.request={kind=.Definition,definition=report}
        service_editor_tab_request(a)
        testing.expect(t,len(a.tabs.items)==2 && a.source_location==selection.source && strings.contains(a.status,"changed"))
        testing.expect(t,os.write_entire_file(stale.file,transmute([]u8)stale.text)==nil)
        select_catalog_container(a,.File,stale.file)
        testing.expect(t,len(a.source_outline.symbols)==0 && a.source_outline.error!="")
        refresh_index(a)
        thread.join(a.index_job.worker); service_index_job(a)
        if !mixed_test_ready(t,a) { return }
        testing.expect(t,len(a.source_outline.symbols)==2 && a.source_outline.symbols[1].source.line==6)
        links=make(map[int]Source_Definition)
        build_source_links(a.catalog,a.source_view_content,&links)
        at:=strings.index(a.source_view_content.text,"odin_report(x)")
        testing.expect(t,links[at].language==.C && strings.has_suffix(links[at].source.file,"api.h"))
    }

    @test
    c_index_refresh_discovers_new_headers :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=mixed_test_project(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !mixed_test_ready(t,a) { return }
        testing.expect(t,os.write_entire_file(e.join_path(root,"extra.c"),
            "#warning unrelated\n#include <odv_new.h>\nint read_extra(void) {return extra();}\n")==nil)
        refresh_index(a)
        thread.join(a.index_job.worker); service_index_job(a)
        idx:=a.catalog.c_index
        if !testing.expect(t,idx!=nil && idx.incomplete) { return }
        message:=c_index_warning(idx)
        testing.expectf(t,strings.contains(message,"extra.c:2") && strings.contains(message,"odv_new.h"),"%s",message)

        testing.expect(t,os.write_entire_file(e.join_path(root,"symbols","odv_new.h"),"static int extra(void) {return 1;}\n")==nil)
        refresh_index(a)
        thread.join(a.index_job.worker); service_index_job(a)
        idx=a.catalog.c_index
        if !testing.expect(t,idx!=nil && !idx.incomplete && len(idx.navigation.files)==5) { return }
        select_catalog_container(a,.File,e.join_path(root,"extra.c"))
        definition:=mixed_test_link(t,a,"extra();")
        testing.expect(t,strings.has_suffix(definition.source.file,"/symbols/odv_new.h"))
    }

    @test
    c_workspace_refresh_relocates_or_drops_symbol :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=mixed_test_project(t,home)
        unit:=e.join_path(root,"a/unit.c")
        {
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            if !mixed_test_ready(t,a) { return }
            select_catalog_container(a,.File,unit)
            // A saved native path and a different spelling of the same file
            // must both select the exact location used by the C index.
            open_source(a,{file=e.cat(root,"/a/./unit.c")})
            source_outline_jump(a,1)
            testing.expect(t,a.source_location.line==5)
            if !testing.expect(t,len(a.source_outline.symbols)>1) { return }
            testing.expect_value(t,a.source_location,a.source_outline.symbols[1].source)
            if !testing.expect_value(t,save_editor_workspace(a),"") { return }
            data,err:=os.read_entire_file(editor_workspace_path(a),context.allocator)
            testing.expect(t,err==nil && strings.contains(string(data),"./a/unit.c") && !strings.contains(string(data),unit))
            testing.expect(t,os.write_entire_file(unit,e.cat("// moved\n",a.source_view_content.text))==nil)
        }
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        if !mixed_test_ready(t,b) { return }
        if !testing.expect(t,b.source_outline.selected==2 && b.source_location.line==6) { return }
        testing.expect_value(t,b.source_location,b.source_outline.symbols[1].source)
        testing.expect_value(t,b.source_view_target_line,6)
        report:=mixed_test_link(t,b,"odin_report(x)")
        testing.expect(t,report.name=="report")
        source_follow_definition(b,report,new_tab=true)
        testing.expect(t,os.write_entire_file(report.source.file,e.cat("// moved\n",b.source_view_content.text))==nil)
        refresh_index(b)
        thread.join(b.index_job.worker); service_index_job(b)
        if !testing.expect(t,b.source_outline.selected>0 && b.source_location.line==report.source.line+1) { return }
        testing.expect(t,b.source_location==b.source_outline.symbols[b.source_outline.selected-1].source)
        switch_editor_tab(b,0)
        testing.expect(t,os.write_entire_file(unit,"int replacement(int x) { return x; }\n")==nil)
        refresh_index(b)
        thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,b.source_view_content.available && b.source_outline.selected==0 && b.source_view_target_line==0)
        testing.expect(t,b.source_location.offset==0 && b.source_location.end_offset==0)
    }

    @test
    c_navigation_requires_a_unique_compatible_target :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=mixed_test_project(t,home)
        unit:=e.join_path(root,"b/unit.c")
        testing.expect(t,os.write_entire_file(unit,"int api_run(int x) { return x; }\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !mixed_test_ready(t,a) { return }
        entry:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        a.preferred_view_mode=.Source
        select_catalog_declaration(a,entry)
        links:=make(map[int]Source_Definition)
        build_source_links(a.catalog,a.source_view_content,&links)
        testing.expect(t,entry.source.offset not_in links)
        mixed_test_actions(a)
        testing.expect(t,!map_test_text(a,"Open C definition") && !map_test_text(a,"Open C declaration"))
        // A standalone prototype can still be opened in both directions.
        testing.expect(t,os.write_entire_file(e.join_path(root,"odviser-c.json"),`{"roots":["symbols"],"headers":["api.h"]}`)==nil)
        refresh_index(a)
        thread.join(a.index_job.worker); service_index_job(a)
        if !testing.expect(t,a.catalog.c_index!=nil && len(a.catalog.c_index.navigation.files)==1) { return }
        mixed_test_actions(a)
        testing.expect(t,!map_test_text(a,"Open C definition") && map_test_text(a,"Open C declaration"))
        mixed_test_click(t,a,"Open C declaration")
        testing.expect(t,strings.has_suffix(a.source_view_content.file,"api.h"))
        mixed_test_click(t,a,"Show Odin bindings")
        mixed_test_click(t,a,"demo.run")
        testing.expect(t,a.source_location.line==9 && strings.has_suffix(a.source_view_content.file,"main.odin"))
    }

    @test
    c_uncalled_prototype_and_single_binding :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=mixed_test_project(t,home)
        odin:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(odin,`package demo
foreign import demo "unit.o"
foreign demo {
    api_run :: proc(x:i32) -> i32 ---
}
main :: proc() {}
`)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"b/unit.c"),"#include \"../api.h\"\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !mixed_test_ready(t,a) { return }
        a.definition_links_enabled=true
        header:=e.join_path(root,"api.h")
        select_catalog_container(a,.File,header)
        // No C code references api_run. Clang still knows its prototype.
        d:=mixed_test_link(t,a,"api_run(int")
        if !testing.expect(t,d.language==.C && strings.has_suffix(d.source.file,"unit.c")) { return }
        mixed_test_token_click(t,a,"api_run(int")
        binding:=mixed_test_link(t,a,"api_run(int")
        testing.expect(t,binding.language==.Odin && binding.name=="api_run")
        mixed_test_click(t,a,"Show Odin bindings")
        testing.expect(t,a.source_location==binding.source)
        mixed_test_token_click(t,a,"api_run :: proc",ctrl=true)
        testing.expect(t,len(a.tabs.items)==2 && a.source_location==d.source)
        switch_editor_tab(a,0)
        testing.expect(t,a.source_location==binding.source)
        // Editing a C target must leave the current Odin selection in place.
        testing.expect(t,os.write_entire_file(d.source.file,"int unrelated(void) { return 0; }\n")==nil)
        mixed_test_token_click(t,a,"api_run :: proc",ctrl=true)
        testing.expect(t,len(a.tabs.items)==2 && a.source_location==binding.source && strings.contains(a.status,"changed"))
        set_analysis_exclusion(a,d.source.file,true)
        thread.join(a.index_job.worker); service_index_job(a)
        omitted:=false
        for row in a.catalog.excluded { if strings.has_suffix(row.path,"unit.c") && row.reason==.Path { omitted=true } }
        testing.expect(t,omitted && len(a.catalog.c_index.navigation.files)==2)
    }
}
