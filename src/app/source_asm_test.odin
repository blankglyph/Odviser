package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    asm_test_project :: proc(t:^testing.T,home:string) -> string {
        root:=e.join_path(home,"project")
        testing.expect(t,os.copy_directory_all(root,"tests/fixtures/foreign_asm")==nil)
        return root
    }

    @test
    asm_source_navigation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=asm_test_project(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        if !testing.expect(t,a.catalog!=nil && a.catalog.asm_index!=nil && a.catalog.c_index==nil) { return }
        a.preferred_view_mode=.Source; a.definition_links_enabled=true
        select_catalog_declaration(a,e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::main")))
        binding:=mixed_test_link(t,a,"port_in(42)")
        mixed_test_token_click(t,a,"port_in(42)")
        if !testing.expect(t,a.source_location==binding.source && binding.language==.Odin) { return }
        source_history_record(a,{})
        d:=mixed_test_link(t,a,"port_in ::")
        testing.expect(t,d.language==.ASM && d.source.line==5 && d.source.column==1)
        mixed_test_click(t,a,"Open ASM definition")
        if !testing.expect(t,a.source_location==d.source && a.source_outline.selected==1) { return }
        source_history_record(a,{})
        testing.expect(t,!visual_code_view_available(a) && !relationships_view_available(a))
        testing.expect(t,mixed_test_link(t,a,"port_in:").source==binding.source)
        testing.expect(t,mixed_test_link(t,a,"port_in,").source==d.source)
        testing.expect(t,mixed_test_link(t,a,"buffer]").source.line==22)
        testing.expect(t,mixed_test_link(t,a,"kernel_main\n").name=="kernel_main")
        testing.expect(t,mixed_test_link(t,a,"helper\nport").source.line==2)
        mixed_test_token_click(t,a,".done\n.done:")
        testing.expect(t,a.source_location.line==9 && a.source_outline.selected==2 && a.source_outline.symbols[1].parent==0)
        source_history_record(a,{})
        source_history_move(a,-1)
        testing.expect(t,a.source_location==d.source)
        source_history_move(a,-1)
        testing.expect(t,a.source_location==binding.source)
        source_history_move(a,1)
        testing.expect(t,a.source_location==d.source)
        mixed_test_token_click(t,a,"trap\n",ctrl=true)
        testing.expect(t,len(a.tabs.items)==2 && a.source_location.line==31 && strings.has_suffix(a.source_location.file,"main.odin"))
        switch_editor_tab(a,0)
        mixed_test_click(t,a,"Show Odin bindings")
        testing.expect(t,a.source_location==binding.source)
        mixed_test_token_click(t,a,"port_in ::")
        testing.expect(t,a.source_location==d.source)
        text_set(&a.query,"API_RUN")
        rows:=cached_catalog_tree(a,&a.catalog_filter_expanded,true)
        selection:View_Selection
        for item in rows {
            if item.language==.ASM && item.label=="api_run" { selection=catalog_tree_selection(a,item) }
        }
        if !testing.expect(t,selection.kind==.Container) { return }
        request_explorer_tab(a,selection); service_editor_tab_request(a)
        testing.expect(t,a.source_location.line==30 && a.source_outline.selected>0)
        mixed_test_click(t,a,"Show Odin bindings")
        mixed_test_click(t,a,"demo.other")
        testing.expect(t,a.source_view_target_line==19)
    }

    @test
    asm_workspace_and_stale_destinations :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=asm_test_project(t,home)
        path:=e.join_path(root,"arch/cpu.asm")
        {
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            select_catalog_container(a,.File,path)
            if !testing.expect(t,len(a.source_outline.symbols)>=4) { return }
            source_outline_jump(a,3)
            testing.expect(t,a.source_location.line==14 && a.source_outline.symbols[3].name=="halt.done")
            if !testing.expect_value(t,save_editor_workspace(a),"") { return }
            bytes,err:=os.read_entire_file(editor_workspace_path(a),context.allocator)
            testing.expect(t,err==nil && strings.contains(string(bytes),"./arch/cpu.asm") && !strings.contains(string(bytes),path))
            testing.expect(t,os.write_entire_file(path,e.cat("; moved\n",a.source_view_content.text))==nil)
        }
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        if !testing.expect(t,b.source_outline.selected==4 && b.source_location.line==15 && b.source_view_target_line==15) { return }
        testing.expect(t,os.write_entire_file(path,"halt:\n.other:\nret\n")==nil)
        refresh_index(b); thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,b.source_outline.selected==0 && b.source_location.offset==0 && b.source_view_target_line==0)
        source_outline_jump(b,1)
        testing.expect(t,os.write_entire_file(path,"global halt\nhalt: ret\n")==nil)
        refresh_index(b); thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,b.source_outline.selected==0 && b.source_location.end_offset==0)
        b.definition_links_enabled=true
        select_catalog_container(b,.File,e.join_path(root,"main.odin"))
        d:=mixed_test_link(t,b,"halt ::")
        testing.expect(t,d.source.line==2)
        testing.expect(t,os.write_entire_file(path,"global halt\n; shifted\nhalt: ret\n")==nil)
        tabs:=len(b.tabs.items)
        source_follow_definition(b,d,new_tab=true)
        testing.expect(t,len(b.tabs.items)==tabs && strings.contains(b.status,"changed"))
        select_catalog_container(b,.File,path)
        links:=make(map[int]Source_Definition)
        build_source_links(b.catalog,b.source_view_content,&links)
        testing.expect(t,len(links)==0 && b.source_outline.error!="")
        set_analysis_exclusion(b,path,true)
        thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,e.asm_source(b.catalog,path)==nil && b.source_outline.excluded)
        found:=false
        for row in b.catalog.excluded { if same_path(row.path,path) && row.reason==.Path { found=true } }
        testing.expect(t,found)
    }

    @test
    asm_and_c_choose_only_unique_definitions :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=asm_test_project(t,home)
        other:=e.join_path(root,"other.asm")
        testing.expect(t,os.write_entire_file(other,"global port_in\nport_in: ret\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.preferred_view_mode=.Source
        check_ambiguous :: proc(t:^testing.T,a:^Editor,alternative:string) {
            entry:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::port_in"))
            select_catalog_declaration(a,entry)
            links:=make(map[int]Source_Definition)
            build_source_links(a.catalog,a.source_view_content,&links)
            testing.expect(t,entry.source.offset not_in links)
            mixed_test_actions(a)
            testing.expect(t,!map_test_text(a,"Open C definition") && !map_test_text(a,"Open ASM definition"))
            testing.expect(t,map_test_text(a,"ASM  arch/cpu.asm:5") && map_test_text(a,alternative))
        }
        check_ambiguous(t,a,"ASM  other.asm:2")
        mixed_test_click(t,a,"ASM  other.asm:2")
        testing.expect(t,same_path(a.source_location.file,other) && a.source_location.line==2)
        unit:=e.join_path(root,"fn.c")
        testing.expect(t,os.write_entire_file(other,"; empty\n")==nil)
        testing.expect(t,os.write_entire_file(unit,"unsigned char port_in(unsigned short x) { return 0; }\n")==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        if a.catalog.c_index.compiler=="" && !#config(ODVISER_REQUIRE_LIBCLANG,false) {
            select_catalog_container(a,.File,e.join_path(root,"main.odin"))
            testing.expect(t,mixed_test_link(t,a,"port_in ::").language==.ASM)
            return
        }
        check_ambiguous(t,a,"C  fn.c:1")
        testing.expect(t,os.write_entire_file(unit,"unsigned char port_in(unsigned short x);\n")==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        mixed_test_actions(a)
        testing.expect(t,map_test_text(a,"Open ASM definition") && map_test_text(a,"Open C declaration"))
        testing.expect(t,mixed_test_link(t,a,"port_in ::").language==.ASM)
    }

    // The optional integration fixture always copies just the source trees.
    // The editor, workspace writer and cache see only the temporary root.
    when #config(ODVISER_ODINOS_SOURCE,"")!="" {
        odinos_test_copy :: proc(t:^testing.T,home:string) -> string {
            root:=e.join_path(home,"project")
            if !testing.expect(t,os.make_directory_all(root)==nil) { return "" }
            for dir in ([]string{"arch","kernel","loader","shared","user"}) {
                src:=e.join_path(#config(ODVISER_ODINOS_SOURCE,""),dir)
                if !testing.expect(t,os.copy_directory_all(e.join_path(root,dir),src)==nil) { return "" }
            }
            return root
        }

        @test
        asm_odinos_navigation :: proc(t:^testing.T) {
            arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
            context.allocator=mem.dynamic_arena_allocator(&arena)
            home:=test_project_path(t)
            root:=odinos_test_copy(t,home)
            if root=="" { return }
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            if !testing.expect(t,a.catalog!=nil && a.catalog.asm_index!=nil && len(a.catalog.asm_index.files)==3) { return }
            a.definition_links_enabled=true; a.preferred_view_mode=.Source
            count:=0
            for &entry in a.catalog.entries {
                if entry.foreign_role!=.Binding { continue }
                select_catalog_declaration(a,&entry)
                d:=mixed_test_link(t,a,e.cat(entry.name," ::"))
                if !testing.expectf(t,d.language==.ASM && d.name==entry.name,"Missing ASM definition for %s",entry.name) { continue }
                mixed_test_token_click(t,a,e.cat(entry.name," ::"))
                loc:=a.source_location
                if !testing.expect(t,loc==d.source && a.source_outline.selected>0) { continue }
                testing.expect(t,a.source_view_content.text[loc.offset:loc.end_offset+1]==e.cat(entry.name,":"))
                mixed_test_click(t,a,"Show Odin bindings")
                testing.expect(t,a.source_location==entry.source)
                count+=1
            }
            testing.expect_value(t,count,12)
            select_catalog_container(a,.File,e.join_path(root,"kernel/main.odin"))
            mixed_test_token_click(t,a,"port_in(0x3fd)")
            if !testing.expect(t,a.source_location.line==6 && a.source_outline.selected>0) { return }
            mixed_test_click(t,a,"Open ASM definition")
            if !testing.expect(t,a.source_location.line==17 && strings.has_suffix(a.source_location.file,"cpu.asm")) { return }
            for jump in ([]struct{token,target:string}{
                {"trap_entry\n","trap_entry"},{".gate\n","setup_cpu.gate"},
                {"stack_top]","stack_top"},{".mapped\n","resume.mapped"},
            }) {
                dest:=mixed_test_link(t,a,jump.token)
                testing.expect(t,dest.language==.ASM && dest.name==jump.target)
            }
            for name in ([]string{"kernel_main","trap"}) {
                select_catalog_container(a,.File,e.join_path(root,"arch/x86_64/cpu.asm"))
                d:=mixed_test_link(t,a,e.cat(name,"\n    ud2") if name=="trap" else "kernel_main\nhalt:")
                testing.expect(t,d.language==.Odin && d.name==name)
                source_follow_definition(a,d)
                testing.expect(t,a.source_location==d.source && a.source_outline.selected>0)
            }
        }
    }
}
