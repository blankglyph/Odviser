package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    reject_output :: proc(t:^testing.T,a:^Editor,path:string) {
        a.profile.output=path
        testing.expectf(t,prepare_diagnostic_outputs(a)!="","Profile accepted %s",path)
        a.profile.output=""; a.screenshot=path
        testing.expectf(t,prepare_diagnostic_outputs(a)!="","Screenshot accepted %s",path)
        a.screenshot=""
        testing.expectf(t,!capture_editor(a,path) && strings.contains(a.status,path),"Capture reached renderer for %s",path)
        testing.expectf(t,write_diagnostic(a,path,transmute([]u8)string("replacement"))!="","Published to %s",path)
    }

    @test
    diagnostic_outputs_preserve_project_and_settings :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=new(Editor); a.root=root; a.explore_only=true; a.settings_root=e.join_path(home,"settings")
        defer delete(a.status_owned,runtime.heap_allocator())
        p:=e.new_project(); p.exploration_source="."
        for i in 0..<50 { append(&p.annotations,e.Annotation{key=fmt.aprintf("declaration%d",i),notes="Reviewed",tags="keep",favorite=true}) }
        if !testing.expect_value(t,e.save_exploration_project(root,&p),"") { return }
        project:=e.project_path(root); before:=report_test_text(t,project)
        reject_output(t,a,project)
        reject_output(t,a,e.cat(e.metadata_dir(root),"/profiles/.././project.json"))
        if rel,ok:=e.relative_path(e.absolute_path("."),project); ok { reject_output(t,a,rel) }
        when ODIN_OS==.Windows {
            reject_output(t,a,strings.to_upper(project))
            reject_output(t,a,e.cat(project,". "))
            reject_output(t,a,e.cat(project,":stream"))
            reject_output(t,a,e.join_path(root,".odviser.","project.json"))
        }
        testing.expect_value(t,report_test_text(t,project),before)
        loaded,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && len(loaded.annotations)==50 && loaded.annotations[49].notes=="Reviewed")
        for name in ([]string{"layout.json","workspace.json","exploration-workspace.json","analysis-exclusions.json",
            "project.lock","analysis-exclusions.json.lock","tracking-snapshot.json","catalog.json","access.json","memory-reviews/v2-example.json",
            "memory-reviews/reviews.lock","cache/index.bin","cache/index.bin.records/data","cache/index.bin.lock",
            "cache/memory.bin","build/program.exe","memory-overview.json","memory-selected.md","memory-filtered.json",".odviser-active.tmp"}) {
            path:=e.join_path(e.metadata_dir(root),name)
            testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)name),"")
            reject_output(t,a,path)
            testing.expect_value(t,report_test_text(t,path),name)
        }
        for name in ([]string{"window.json","recent-projects.json","recent-projects.json.lock","memory-preload.txt","memory-investigation-view.txt",".odviser-123.tmp"}) {
            path:=e.join_path(a.settings_root,name)
            testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)name),"")
            reject_output(t,a,path)
            testing.expect_value(t,report_test_text(t,path),name)
        }
        other:=e.join_path(home,"other")
        a.explore_only=false
        reject_output(t,a,e.project_path(other))
        reject_output(t,a,e.join_path(e.metadata_dir(other),"workspace.json","file.png"))
        reject_output(t,a,e.join_path(e.project_cache_dir(other),"nested","new.png"))
        reject_output(t,a,e.join_path(e.metadata_dir(other),"memory-reviews","new.json"))
        testing.expect(t,!os.exists(other))
    }

    @test
    diagnostic_outputs_handle_aliases_and_safe_names :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=new(Editor); a.root=root; a.explore_only=true; a.settings_root=e.join_path(home,"settings")
        defer delete(a.status_owned,runtime.heap_allocator())
        dir:=e.metadata_dir(root); project:=e.project_path(root)
        testing.expect_value(t,e.write_metadata_file(project,transmute([]u8)string("preserve me")),"")
        alias:=e.join_path(home,"linked.png")
        if testing.expect(t,os.link(project,alias)==nil) { reject_output(t,a,alias) }
        link:=e.join_path(home,"linked-folder")
        if os.symlink(dir,link)==nil { reject_output(t,a,e.join_path(link,"project.json")) }
        file_link:=e.join_path(home,"file-link.json")
        if os.symlink(project,file_link)==nil { reject_output(t,a,file_link) }
        testing.expect_value(t,report_test_text(t,project),"preserve me")
        reject_output(t,a,e.join_path(root,"main.odin"))
        reject_output(t,a,e.cat(dir,"/../escaped.png"))
        reject_output(t,a,e.join_path(root,".odviser-other","test.json"))
        for path in ([]string{e.join_path(dir,"capture.png"),e.join_path(dir,"profiles","project.json"),
            e.join_path(dir,"memory-navigation.json"),e.join_path(home,"window.json"),e.join_path(home,"project.json"),
            e.join_path(a.settings_root,"diagnostics.json")}) {
            a.profile.output=path; testing.expect_value(t,prepare_diagnostic_outputs(a),"")
            testing.expect_value(t,write_diagnostic(a,path,transmute([]u8)string("first")),"")
            testing.expect_value(t,write_diagnostic(a,path,transmute([]u8)string("second")),"")
            testing.expect_value(t,report_test_text(t,path),"second")
        }
        // A destination that passed preflight becomes an alias before publication.
        late:=e.join_path(home,"late.png"); a.screenshot=late
        testing.expect_value(t,prepare_diagnostic_outputs(a),"")
        testing.expect(t,os.link(project,late)==nil)
        testing.expect(t,write_diagnostic(a,late,transmute([]u8)string("late"))!="")
        testing.expect_value(t,report_test_text(t,project),"preserve me")
    }

    @test
    diagnostic_outputs_unwritable_metadata :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=new(Editor); a.root=root; a.explore_only=true
        dir:=e.metadata_dir(root); path:=e.join_path(dir,"profile.json")
        testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)string("previous")),"")
        if !fixture_writable(t,dir,false) { return }
        defer fixture_writable(t,dir,true)
        testing.expect(t,write_diagnostic(a,path,transmute([]u8)string("replacement"))!="")
        testing.expect_value(t,report_test_text(t,path),"previous")
        testing.expect_value(t,write_diagnostic(a,e.join_path(home,"external.json"),transmute([]u8)string("ok")),"")
    }
}
