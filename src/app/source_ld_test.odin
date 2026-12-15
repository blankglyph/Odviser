package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    ld_test_project :: proc(t:^testing.T,home:string) -> string {
        root:=e.join_path(home,"project")
        testing.expect(t,os.copy_directory_all(root,"tests/fixtures/foreign_ld")==nil)
        return root
    }

    @test
    ld_source_links_and_explorer :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=ld_test_project(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        a.definition_links_enabled=true; a.preferred_view_mode=.Source
        text_set(&a.query,".text"); text_set(&a.filter_package,"LD")
        rows:=cached_catalog_tree(a,&a.catalog_filter_expanded,true)
        selection:View_Selection
        for item in rows {
            if item.language==.LD && item.label==".text" { selection=catalog_tree_selection(a,item) }
        }
        if !testing.expect(t,selection.kind==.Container) { return }
        catalog_open_selection(a,selection,nil)
        if !testing.expect(t,a.source_view_target_line==12 && a.source_outline.selected==4) { return }
        testing.expect(t,a.source_outline.symbols[4].parent==3 && a.source_outline.symbols[3].child_count==2)
        testing.expect(t,!visual_code_view_available(a) && !relationships_view_available(a))
        testing.expect(t,mixed_test_link(t,a,".text) +").source==selection.source)
        testing.expect(t,mixed_test_link(t,a,"ROM);").source.line==5)
        testing.expect(t,mixed_test_link(t,a,"__end -").source.line==16)
        start:=mixed_test_link(t,a,"boot_init)")
        testing.expect(t,start.language==.Odin && start.name=="entry")
        source_history_record(a,{})
        mixed_test_token_click(t,a,"boot_init)")
        if !testing.expect(t,a.source_location==start.source) { return }
        source_history_record(a,{})
        source_history_move(a,-1)
        testing.expect(t,a.source_location==selection.source)
        source_history_move(a,1)
        testing.expect(t,a.source_location==start.source)
        d:=mixed_test_link(t,a,"limit: u8")
        testing.expect(t,d.language==.LD && d.name=="__end")
        mixed_test_token_click(t,a,"limit: u8",ctrl=true)
        if !testing.expect(t,len(a.tabs.items)==2 && a.source_location==d.source) { return }
        mixed_test_click(t,a,"Show Odin bindings")
        testing.expect(t,a.source_location.line==10 && strings.has_suffix(a.source_location.file,"main.odin"))
        mixed_test_click(t,a,"Open linker symbol")
        testing.expect(t,a.source_location==d.source)
        select_catalog_container(a,.File,e.join_path(root,"early.asm"))
        testing.expect(t,mixed_test_link(t,a,"__end]").source==d.source)
        mixed_test_token_click(t,a,"__start,")
        testing.expect(t,a.source_location.line==14 && a.source_outline.selected==5)
        mixed_test_token_click(t,a,"__start =")
        testing.expect(t,a.source_location.line==8 && strings.has_suffix(a.source_location.file,"main.odin"))
    }

    @test
    ld_workspace_refresh_and_exclusions :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=ld_test_project(t,home)
        path:=e.join_path(root,"link/layout.ld")
        {
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            select_catalog_container(a,.File,path)
            source_outline_jump(a,3)
            if !testing.expect(t,a.source_location.line==12 && save_editor_workspace(a)=="") { return }
            testing.expect(t,os.write_entire_file(path,e.cat("/* moved */\n",a.source_view_content.text))==nil)
        }
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        if !testing.expect(t,b.source_outline.selected==4 && b.source_location.line==13) { return }
        entry:=mixed_test_link(t,b,"boot_init)")
        testing.expect(t,entry.language==.Odin)
        testing.expect(t,os.write_entire_file(path,"SECTIONS { .changed : { *(.text) } }\n")==nil)
        d:=mixed_test_link(t,b,".text) +")
        source_follow_definition(b,d,new_tab=true)
        testing.expect(t,len(b.tabs.items)==1 && strings.contains(b.status,"changed"))
        refresh_index(b); thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,b.source_outline.selected==0 && b.source_view_target_line==0 && b.source_location.end_offset==0)
        testing.expect(t,len(b.source_outline.symbols)==1 && b.source_outline.symbols[0].name==".changed")
        set_analysis_exclusion(b,path,true)
        thread.join(b.index_job.worker); service_index_job(b)
        testing.expect(t,e.ld_source(b.catalog,path)==nil && b.source_outline.excluded)
        found:=false
        for row in b.catalog.excluded { if row.reason==.Path && same_path(row.path,path) { found=true } }
        testing.expect(t,found)
    }

    when #config(ODVISER_ODINOS_SOURCE,"")!="" {
        @test
        ld_odinos_navigation :: proc(t:^testing.T) {
            arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
            context.allocator=mem.dynamic_arena_allocator(&arena)
            home:=test_project_path(t); root:=odinos_test_copy(t,home)
            if root=="" { return }
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            if !testing.expect(t,a.catalog!=nil && a.catalog.ld_index!=nil && len(a.catalog.ld_index.files)==2) { return }
            a.definition_links_enabled=true
            kernel:=e.join_path(root,"arch/x86_64/kernel.ld")
            user:=e.join_path(root,"arch/x86_64/user.ld")
            for file in ([]string{user,kernel}) {
                select_catalog_container(a,.File,file)
                for name in ([]string{".text",".rodata",".data",".bss","/DISCARD/"}) {
                    at:=source_outline_find(a.source_outline.symbols[:],name)
                    if !testing.expectf(t,at>=0,"No outline row for %s",name) { return }
                    source_outline_jump(a,at)
                    loc:=a.source_location
                    testing.expect(t,a.source_view_content.text[loc.offset:loc.end_offset]==name)
                }
                d:=mixed_test_link(t,a,"code\n")
                testing.expect(t,d.language==.LD && d.source.line==3 && same_path(file,d.source.file))
            }
            start:=mixed_test_link(t,a,"_start)")
            testing.expect(t,start.language==.ASM && start.source.line==6 && strings.has_suffix(start.source.file,"cpu.asm"))
            mixed_test_token_click(t,a,"_start)")
            if !testing.expect(t,a.source_location==start.source && a.source_outline.selected>0) { return }
            mixed_test_token_click(t,a,"kernel_main\nhalt:")
            testing.expect(t,a.source_location.line==26 && strings.has_suffix(a.source_location.file,"kernel/main.odin"))
            select_catalog_container(a,.File,user)
            mixed_test_token_click(t,a,"user_main)")
            if !testing.expect(t,same_path(a.source_location.file,user) && a.source_outline.selected==1) { return }
            mixed_test_actions(a)
            testing.expect(t,map_test_text(a,"8 entry points for user_main"))
            mixed_test_click(t,a,"Odin  user/shell/main.odin:42")
            testing.expect(t,a.source_location.line==42 && strings.has_suffix(a.source_location.file,"user/shell/main.odin"))
        }
    }
}
