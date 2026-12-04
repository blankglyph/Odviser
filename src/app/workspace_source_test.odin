package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    // Keep the command independent of the generated temporary directory name.
    workspace_link_fixture :: proc(t:^testing.T,home:string) -> bool {
        when ODIN_OS==.Windows {
            child,err:=os.process_start({working_dir=home,command=[]string{
                "powershell.exe","-NoProfile","-NonInteractive","-Command",
                "New-Item -ItemType Junction -Path copy/sub -Target (Resolve-Path original/sub).Path -ErrorAction Stop",
            }})
            if !testing.expect(t,err==nil) { return false }
            result,wait:=os.process_wait(child)
            if !testing.expect(t,wait==nil && result.exit_code==0) { return false }
        } else {
            if !testing.expect(t,os.symlink(e.join_path(home,"original","sub"),e.join_path(home,"copy","sub"))==nil) { return false }
        }
        file:=e.join_path(home,"copy","sub","hidden.odin")
        data,read_err:=os.read_entire_file(file,context.temp_allocator)
        return testing.expect(t,read_err==nil && strings.contains(string(data),"ORIGINAL_SECRET") && e.validate_plain_path(file)!="")
    }

    workspace_source_open :: proc(t:^testing.T,home,root:string) -> ^Editor {
        a:=switch_test_open(t,home,root)
        thread.join(a.index_job.worker); service_index_job(a); ensure_editor_tab(a)
        return a
    }

    @test
    copied_workspace_rejects_linked_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        original,copy:=e.join_path(home,"original"),e.join_path(home,"copy")
        link:=e.join_path(copy,"sub")
        testing.expect(t,os.make_directory_all(e.join_path(original,"sub"))==nil && os.make_directory_all(e.metadata_dir(copy))==nil)
        file:=e.join_path(original,"sub","hidden.odin")
        testing.expect(t,os.write_entire_file(file,"package sample\nORIGINAL_SECRET :: 42\n")==nil)
        for root in ([]string{original,copy}) {
            testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package sample\nlocal :: 1\n")==nil)
        }
        a:=workspace_source_open(t,home,original); defer switch_test_close(a)
        select_catalog_container(a,.File,e.join_path(original,"main.odin"))
        new_editor_tab(a); select_catalog_container(a,.File,file)
        append(&a.navigation,Nav_Location{kind=.Body,body_source={file=file}})
        a.mode_views[0].navigation=a.navigation
        a.mode_views[0].source_identity.file=file
        if !testing.expect(t,save_editor_workspace(a)=="" && strings.contains(a.source_text,"ORIGINAL_SECRET")) { return }
        testing.expect(t,os.copy_file(e.join_path(e.metadata_dir(copy),"exploration-workspace.json"),editor_workspace_path(a))==nil)
        if !workspace_link_fixture(t,home) { return }
        defer os.remove(link)
        b:=workspace_source_open(t,home,copy); defer switch_test_close(b)
        if !testing.expect(t,b.catalog!=nil && b.catalog.file_count==1 && len(b.tabs.items)==2 && len(b.navigation)==1) { return }
        testing.expect(t,!b.source_view_content.available && b.source_text=="" && b.source_location.file=="")
        testing.expect(t,b.source_view_selection.path=="" && b.navigation[0].body_source.file=="")
        testing.expect(t,b.mode_views[0].navigation[0].body_source.file=="" && b.mode_views[0].source_identity.file=="")
        testing.expect(t,persistence_notice(b)!="")
        switch_editor_tab(b,0)
        testing.expect(t,strings.contains(b.source_text,"local :: 1") && strings.contains(a.source_text,"ORIGINAL_SECRET"))
    }

    @test
    parked_workspace_rechecks_source_before_read :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); copy:=e.join_path(home,"copy")
        link:=e.join_path(copy,"sub")
        file:=e.join_path(link,"hidden.odin")
        for root in ([]string{copy,e.join_path(home,"original")}) {
            testing.expect(t,os.make_directory_all(e.join_path(root,"sub"))==nil)
            data:="package sample\nLOCAL :: 1\n" if root==copy else "package sample\nORIGINAL_SECRET :: 42\n"
            testing.expect(t,os.write_entire_file(e.join_path(root,"sub","hidden.odin"),data)==nil)
        }
        main:=e.join_path(copy,"main.odin")
        testing.expect(t,os.write_entire_file(main,"package sample\nentry :: 1\n")==nil)
        a:=workspace_source_open(t,home,copy)
        select_catalog_container(a,.File,file); new_editor_tab(a); select_catalog_container(a,.File,main)
        testing.expect_value(t,save_editor_workspace(a),"")
        switch_test_close(a)
        b:=workspace_source_open(t,home,copy); defer switch_test_close(b)
        if !testing.expect(t,len(b.tabs.items)==2 && b.tabs.items[0].workspace_tab!=nil && same_path(b.tabs.items[0].workspace_tab.source_file,file)) { return }
        if !testing.expect(t,os.rename(link,e.join_path(home,"parked"))==nil) || !workspace_link_fixture(t,home) { return }
        defer os.remove(link)
        // Source verification also revisits the directories of previously indexed files.
        testing.expect_value(t,e.count_changed_sources(copy,&b.catalog.analysis_settings,b.catalog.sources[:]),1)
        cfg:=e.new_project().config
        append(&cfg.loaded_packages,link)
        explicit:=e.build_catalog(copy,&cfg)
        testing.expect_value(t,explicit.file_count,1)
        append(&cfg.library_roots,link)
        explicit=e.build_catalog(copy,&cfg)
        testing.expect_value(t,explicit.file_count,1)
        switch_editor_tab(b,0)
        testing.expect(t,!b.source_view_content.available && b.source_text=="")
        testing.expect(t,!source_content_for_file(file).available)
        testing.expect(t,!view_selection_source(b,{kind=.Container,container_kind=.File,path=file}).available)
        switch_editor_tab(b,1)
        open_source(b,{file=file},.New_Tab)
        testing.expect(t,len(b.tabs.items)==2 && strings.contains(b.source_text,"entry :: 1"))
    }

    @test
    workspace_source_missing_traversal_and_file_links :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        outside:=e.join_path(home,"outside.odin")
        file:=e.join_path(root,"local.odin")
        testing.expect(t,os.write_entire_file(outside,"package lib\nOUTSIDE :: 42\n")==nil)
        testing.expect(t,os.write_entire_file(file,"package sample\ninside :: 1\n")==nil)
        a:=workspace_source_open(t,home,root)
        select_catalog_container(a,.File,file)
        testing.expect(t,strings.contains(a.source_text,"inside") && save_editor_workspace(a)=="")
        switch_test_close(a)
        testing.expect(t,os.remove(file)==nil)
        b:=workspace_source_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,!b.source_view_content.available && b.source_text=="" && persistence_notice(b)!="")
        paths:=Workspace_Paths{root=root,catalog=b.catalog}
        for bad in ([]string{"../outside.odin","./sub/../../outside.odin","./sub/../main.odin","./main.odin\x00.txt","..\\outside.odin",outside}) {
            testing.expect_value(t,workspace_file(&paths,bad),"")
        }
        when ODIN_OS==.Windows {
            testing.expect_value(t,workspace_file(&paths,"./main.odin:stream"),"")
            testing.expect(t,same_path(workspace_file(&paths,"./MAIN.ODIN"),e.join_path(root,"main.odin")))
        }
        linked:bool
        when ODIN_OS==.Windows {
            // core:os returns Unsupported on Windows even with Developer Mode enabled.
            child,err:=os.process_start({working_dir=home,command=[]string{
                "powershell.exe","-NoProfile","-NonInteractive","-Command",
                "New-Item -ItemType SymbolicLink -Path project/local.odin -Target (Resolve-Path outside.odin).Path -ErrorAction Stop",
            }})
            if !testing.expect(t,err==nil) { return }
            result,wait:=os.process_wait(child)
            linked=wait==nil && result.exit_code==0
        } else { linked=os.symlink(outside,file)==nil }
        if linked {
            defer os.remove(file)
            testing.expect_value(t,workspace_file(&paths,"./local.odin"),"")
            open_source(b,{file=file})
            testing.expect(t,!b.source_view_content.available && b.source_text=="")
            testing.expect(t,!source_content_for_node(b,&e.Node{source={file=file,line=1}}).available)
        }
    }

    @test
    workspace_source_external_dependency_follows_current_catalog :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        library:=e.join_path(home,"dependency")
        external:=e.join_path(library,"lib.odin")
        testing.expect(t,os.make_directory_all(library)==nil)
        testing.expect(t,os.write_entire_file(external,"package lib\nEXTERNAL :: 123\n")==nil)
        p:=e.new_project(); append(&p.config.library_roots,library)
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        a:=workspace_source_open(t,home,root)
        select_catalog_container(a,.File,external)
        new_editor_tab(a); select_catalog_container(a,.File,e.join_path(root,"main.odin"))
        testing.expect_value(t,save_editor_workspace(a),"")
        switch_test_close(a)
        moved:=e.join_path(home,"moved")
        if !testing.expect(t,os.rename(root,moved)==nil) { return }
        b:=workspace_source_open(t,home,moved); defer switch_test_close(b)
        testing.expect(t,strings.contains(b.source_text,"helper") && e.path_is_within(moved,b.source_location.file))
        switch_editor_tab(b,0)
        testing.expect(t,same_path(b.source_location.file,external) && strings.contains(b.source_text,"EXTERNAL"))
        c:=workspace_source_open(t,home,moved); defer switch_test_close(c)
        if !testing.expect(t,len(c.tabs.items)==2 && c.tabs.items[0].workspace_tab!=nil) { return }
        c.project.config.library_roots=nil
        refresh_index(c); thread.join(c.index_job.worker); service_index_job(c)
        switch_editor_tab(c,0)
        testing.expect(t,c.catalog.file_count==1 && !c.source_view_content.available && c.source_text=="" && persistence_notice(c)!="")
    }
}
