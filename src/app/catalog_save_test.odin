package main

import "base:runtime"
import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    // Hold a real job before discovery until Save has queued the request.
    // Retirement also releases the gate so an assertion failure can clean up.
    catalog_save_fixture :: proc(t:^testing.T,home:string,gate:^bool) -> ^Editor {
        root:=e.join_path(home,"outgoing")
        testing.expect(t,os.make_directory_all(root)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package demo\noriginal :: proc() {}\n")==nil)
        a:=switch_test_open(t,home,root)
        ensure_editor_tab(a)
        e.destroy_job(a.index_job)
        heap:=runtime.default_context().allocator
        j:=new(e.Job,heap); a.index_job=j
        mem.dynamic_arena_init(&j.arena,heap,heap)
        context.allocator=mem.dynamic_arena_allocator(&j.arena)
        j.kind=.Index; j.root=a.root; j.config=e.resolved_config(a.root,a.project.config)
        e.begin_source_guard(&j.source_guard,j.root,&j.config,&j.scope_guard)
        State :: struct { job:^e.Job, gate:^bool }
        state:=new(State); state^={j,gate}
        j.worker=thread.create(proc(worker:^thread.Thread) {
            s:=(^State)(worker.data)
            for !sync.atomic_load(s.gate) && !e.is_stopping(s.job) { thread.yield() }
            worker.data=s.job
            e.job_worker(worker)
        })
        j.worker.data=state; thread.start(j.worker)
        return a
    }

    catalog_save_path :: proc(root:string) -> string { return e.join_path(e.metadata_dir(root),"catalog.json") }

    check_catalog_export :: proc(t:^testing.T,root,name:string) {
        data,err:=os.read_entire_file(catalog_save_path(root),context.allocator)
        report:Exploration_Report
        if !testing.expect(t,err==nil && json.unmarshal(data,&report)==nil) { return }
        testing.expect(t,report.format_version==2 && report.source_root==e.canonical_path(root) && report.file_count==1)
        found:=false
        for entry in report.declarations {
            if entry.name==name && entry.active && entry.project_source && e.path_is_within(root,entry.source.file) { found=true }
        }
        testing.expectf(t,found,"Missing declaration %s from %s",name,root)
    }

    @test
    explicit_catalog_save_survives_immediate_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); gate:bool
        a:=catalog_save_fixture(t,home,&gate); defer switch_test_close(a)
        outgoing:=a.root; incoming:=e.join_path(home,"incoming")
        testing.expect(t,os.make_directory_all(incoming)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(incoming,"other.odin"),"package demo\nincoming :: 1\n")==nil)
        job:=a.index_job
        for note in ([]string{"first","last"}) {
            e.annotation(&a.project,"original").notes=note
            text_set(&a.query,note); a.left_width=376; a.dirty=true
            main_menu_run(a,.Save)
            testing.expect(t,a.pending_catalog_root==outgoing && !a.dirty && a.index_job==job && !os.exists(catalog_save_path(outgoing)))
            testing.expect(t,strings.contains(a.status,"pending"))
            saved,err:=e.load_project_file(e.exploration_project_path(outgoing))
            testing.expect(t,err=="" && e.annotation(&saved,"original").notes==note && saved.workspace.left_width==376)
            bytes,read_err:=os.read_entire_file(editor_workspace_path(a),context.allocator)
            workspace:Workspace_State
            testing.expect(t,read_err==nil && json.unmarshal(bytes,&workspace)==nil && workspace.search==note)
        }
        sync.atomic_store(&gate,true)
        if !testing.expect(t,open_project_directory(a,incoming),a.status) { return }
        check_catalog_export(t,outgoing,"original")
        thread.join(a.index_job.worker); service_index_job(a); service_pending_catalog_save(a)
        testing.expect(t,a.pending_catalog_root=="" && !os.exists(catalog_save_path(incoming)))
        a.dirty=true
        testing.expect_value(t,save_editor_on_leave(a),"")
        testing.expect(t,!os.exists(catalog_save_path(incoming)))
    }

    @test
    explicit_catalog_save_finishes_on_shutdown_without_ui_poll :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); gate:bool
        a:=catalog_save_fixture(t,home,&gate); root:=a.root
        job:=a.index_job
        testing.expect_value(t,save_editor_on_leave(a),"")
        testing.expect(t,!os.exists(catalog_save_path(root)) && !e.job_done(job))
        save_workspace(a)
        e.annotation(&a.project,"original").notes="after Save"; a.dirty=true
        sync.atomic_store(&gate,true)
        testing.expect_value(t,save_editor_on_leave(a),"")
        testing.expect(t,a.index_job==job && a.catalog==nil && a.pending_catalog_root=="" && a.status=="Workspace and source catalog saved")
        switch_test_close(a)
        check_catalog_export(t,root,"original")
        saved,err:=e.load_project_file(e.exploration_project_path(root))
        testing.expect(t,err=="" && e.annotation(&saved,"original").notes=="after Save")
    }

    @test
    pending_catalog_save_follows_replacement_index_and_current_scope :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); gate:bool
        a:=catalog_save_fixture(t,home,&gate); defer switch_test_close(a)
        save_workspace(a)
        excluded:=e.join_path(a.root,"main.odin")
        testing.expect(t,os.write_entire_file(e.join_path(a.root,"selected_linux.odin"),"package demo\nselected :: 2\n")==nil)
        a.project.config.target="linux_amd64"; a.dirty=true
        refresh_index(a)
        thread.join(a.index_job.worker)
        // Another window updates project exclusions after publication.
        testing.expect_value(t,save_analysis_exclusion(a,excluded,true),"")
        testing.expect_value(t,save_editor_on_leave(a),"")
        check_catalog_export(t,a.root,"selected")
        testing.expect(t,a.index_job.catalog.build_target=="linux_amd64" && len(a.index_job.catalog.analysis_settings.exclusions.paths)==1)
    }

    @test
    cancelled_or_incomplete_index_preserves_previous_catalog :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); gate:bool
        a:=catalog_save_fixture(t,home,&gate); defer switch_test_close(a)
        save_workspace(a)
        path:=catalog_save_path(a.root)
        testing.expect(t,os.write_entire_file(path,"previous export")==nil)
        e.stop_job(a.index_job)
        testing.expect(t,strings.contains(save_editor_on_leave(a),"cancelled") && a.pending_catalog_root=="")
        missing:=e.join_path(home,"missing-library")
        append(&a.project.config.library_roots,missing)
        refresh_index(a)
        thread.join(a.index_job.worker)
        save_workspace(a)
        testing.expect(t,strings.contains(a.status,"missing-library") && a.pending_catalog_root=="")
        data,err:=os.read_entire_file(path,context.allocator)
        testing.expect(t,err==nil && string(data)=="previous export")
    }

    @test
    failed_catalog_export_is_reported_and_can_be_retried :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); gate:bool
        a:=catalog_save_fixture(t,home,&gate); defer switch_test_close(a)
        root:=a.root; path:=catalog_save_path(root); other:=e.join_path(home,"other")
        testing.expect(t,os.make_directory_all(other)==nil && os.make_directory_all(path)==nil)
        save_workspace(a); sync.atomic_store(&gate,true)
        testing.expect(t,!open_project_directory(a,other) && a.root==root && strings.contains(a.status,"Could not save"))
        testing.expect(t,a.pending_catalog_root=="" && !os.exists(catalog_save_path(other)))
        testing.expect(t,os.remove(path)==nil)
        service_pending_catalog_save(a)
        testing.expect(t,!os.exists(path),"A failed write must not retry every frame")
        save_workspace(a); check_catalog_export(t,root,"original")
        thread.join(a.index_job.worker)
        testing.expect(t,os.write_entire_file(path,"previous export")==nil)
        for i in 0..<2 {
            j:=a.index_job
            switch i {
            case 0: j.exit_code=1
            case 1: j.exit_code=0; j.catalog.root=other
            }
            save_workspace(a)
            testing.expect(t,strings.contains(a.status,"Could not save") && a.pending_catalog_root=="")
            data,err:=os.read_entire_file(path,context.allocator)
            testing.expect(t,err==nil && string(data)=="previous export" && !os.exists(catalog_save_path(other)))
        }
    }
}
