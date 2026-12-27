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
        hold_catalog_index(a,gate)
        return a
    }

    hold_catalog_index :: proc(a:^Editor,gate:^bool) {
        e.destroy_job(a.index_job)
        heap:=runtime.default_context().allocator
        j:=new(e.Job,heap); a.index_job=j
        mem.dynamic_arena_init(&j.arena,heap,heap)
        context.allocator=mem.dynamic_arena_allocator(&j.arena)
        j.kind=.Index; j.root=a.root; j.config=e.resolved_config(a.root,a.project.config)
        j.git_ignore=e.load_git_ignore(j.root,j.config.exclusions)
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
    }

    catalog_save_path :: proc(root:string) -> string { return e.join_path(e.metadata_dir(root),"catalog.json") }

    await_catalog_export :: proc(t:^testing.T,a:^Editor) {
        for _ in 0..<16 {
            if a.pending_catalog_root=="" { return }
            if a.scan_job!=nil { thread.join(a.scan_job.worker); service_index_job(a) }
            if a.catalog_export!=nil { thread.join(a.catalog_export.worker) }
            else if !e.job_preview_ready(a.index_job) && a.index_job!=nil { thread.join(a.index_job.worker) }
            service_pending_catalog_save(a)
        }
        testing.expect(t,a.pending_catalog_root=="","Catalog export did not finish")
    }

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
    explicit_catalog_save_rechecks_changed_source_and_focus_scan :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for focus in ([]bool{true,false}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            path:=e.join_path(root,"main.odin")
            testing.expect(t,os.write_entire_file(path,"package sample\nsecond :: proc() {}\n")==nil)
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            index_cache_test_service(t,a); ensure_editor_tab(a)
            save_workspace(a); await_catalog_export(t,a)
            check_catalog_export(t,root,"second")
            info,_:=os.stat(path,context.temp_allocator)
            testing.expect(t,os.write_entire_file(path,"package sample\nthirdX :: proc() {}\n")==nil)
            testing.expect(t,os.chtimes(path,info.access_time,info.modification_time)==nil)
            if focus {
                service_source_scan(a,false); service_source_scan(a,true)
                if !testing.expect(t,a.scan_job!=nil) { return }
                thread.join(a.scan_job.worker)
                testing.expect_value(t,a.scan_job.changed_sources,1)
            }
            main_menu_run(a,.Save)
            testing.expect(t,a.pending_catalog_root==root && !strings.contains(a.status,"catalog saved"))
            check_catalog_export(t,root,"second")
            await_catalog_export(t,a)
            check_catalog_export(t,root,"thirdX")
            testing.expect(t,!strings.contains(report_test_text(t,catalog_save_path(root)),"second"))
            testing.expect(t,a.status=="Workspace and source catalog saved")
        }
    }

    @test
    catalog_save_rechecks_staged_report_on_switch_and_shutdown :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for switching in ([]bool{false,true}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            other:=e.join_path(home,"other")
            testing.expect(t,os.make_directory_all(other)==nil)
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            index_cache_test_service(t,a); ensure_editor_tab(a)
            save_workspace(a)
            if !testing.expect(t,a.catalog_export!=nil) { return }
            thread.join(a.catalog_export.worker)
            tmp:=strings.clone(a.catalog_export.tmp)
            testing.expect(t,os.exists(tmp) && !os.exists(catalog_save_path(root)))
            // The worker finished its full content comparison, but the
            // editor has not yet accepted the staged report.
            testing.expect(t,os.remove(e.join_path(root,"main.odin"))==nil)
            testing.expect(t,os.write_entire_file(e.join_path(root,"added.odin"),"package sample\nfresh :: 1\n")==nil)
            if switching { testing.expect(t,open_project_directory(a,other),a.status) }
            else { testing.expect_value(t,save_editor_on_leave(a),"") }
            testing.expect(t,!os.exists(tmp) && !os.exists(catalog_save_path(other)))
            check_catalog_export(t,root,"fresh")
        }
    }

    @test
    catalog_save_rechecks_settings_and_coalesces_repeated_requests :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        index_cache_test_service(t,a); ensure_editor_tab(a)
        original:=a.index_job
        save_workspace(a)
        if !testing.expect(t,a.catalog_export!=nil) { return }
        thread.join(a.catalog_export.worker)
        e.annotation(&a.project,"run").notes="latest"; a.dirty=true
        save_workspace(a); await_catalog_export(t,a)
        testing.expect(t,a.index_job==original && a.catalog_export==nil && !a.dirty)
        saved,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && e.annotation(&saved,"run").notes=="latest")
        check_catalog_export(t,root,"run")
        save_workspace(a)
        thread.join(a.catalog_export.worker)
        old_tmp:=strings.clone(a.catalog_export.tmp)
        a.project.config.target="linux_amd64"
        testing.expect_value(t,save_analysis_exclusion(a,e.join_path(root,"main.odin"),true),"")
        service_pending_catalog_save(a)
        testing.expect(t,a.pending_catalog_root==root && !os.exists(old_tmp))
        check_catalog_export(t,root,"run")
        await_catalog_export(t,a)
        report:Exploration_Report
        data,read_err:=os.read_entire_file(catalog_save_path(root),context.allocator)
        testing.expectf(t,read_err==nil && json.unmarshal(data,&report)==nil,"%v %s",read_err,string(data))
        testing.expect_value(t,report.format_version,2)
        testing.expect_value(t,report.file_count,0)
        testing.expect_value(t,len(report.declarations),0)
        testing.expect_value(t,a.index_job.catalog.build_target,"linux_amd64")
        testing.expect_value(t,a.status,"Workspace and source catalog saved")
    }

    @test
    catalog_save_continuous_changes_preserve_previous_export :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        index_cache_test_service(t,a); ensure_editor_tab(a)
        path:=catalog_save_path(root)
        testing.expect(t,os.write_entire_file(path,"previous export")==nil)
        save_workspace(a)
        for i in 0..<4 {
            if !testing.expect(t,a.catalog_export!=nil) { return }
            thread.join(a.catalog_export.worker)
            a.project.config.target="linux_amd64" if i%2==0 else "windows_amd64"
            service_pending_catalog_save(a)
            testing.expect(t,report_test_text(t,path)=="previous export")
            if i<3 {
                thread.join(a.index_job.worker)
                service_pending_catalog_save(a)
            }
        }
        testing.expect(t,a.pending_catalog_root=="" && a.catalog_export==nil && strings.contains(a.status,"kept changing"))
        save_workspace(a); await_catalog_export(t,a)
        check_catalog_export(t,root,"run")
    }

    @test
    staged_catalog_save_rejects_cancellation_and_unreadable_input :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        index_cache_test_service(t,a); ensure_editor_tab(a)
        path:=catalog_save_path(root); source:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(path,"previous export")==nil)
        if !fixture_writable(t,source,false,deny_read=true) { return }
        defer fixture_writable(t,source,true,deny_read=true)
        save_workspace(a); await_catalog_export(t,a)
        testing.expect(t,strings.contains(a.status,"Could not save") && report_test_text(t,path)=="previous export")
        if !fixture_writable(t,source,true,deny_read=true) { return }
        save_workspace(a)
        if !testing.expect(t,a.catalog_export!=nil) { return }
        thread.join(a.catalog_export.worker)
        tmp:=strings.clone(a.catalog_export.tmp)
        e.stop_job(a.index_job)
        testing.expect(t,strings.contains(service_pending_catalog_save(a),"cancelled"))
        testing.expect(t,!os.exists(tmp) && report_test_text(t,path)=="previous export" && a.pending_catalog_root=="")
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
        save_workspace(a); await_catalog_export(t,a); check_catalog_export(t,root,"original")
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
