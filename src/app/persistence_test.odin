package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    // Only called on fresh, disposable fixtures. Directory rules do not
    // propagate to children. File rules simulate a denied metadata read.
    fixture_writable :: proc(t:^testing.T,path:string,writable:bool,deny_read:=false) -> bool {
        when ODIN_OS==.Windows {
            args:=[]string{"icacls.exe",path,"/deny","*S-1-1-0:(WD,AD)","/Q"}
            if deny_read { args[3]="*S-1-1-0:(RD)" }
            if writable { args[2]="/remove:d"; args[3]="*S-1-1-0" }
            process,err:=os.process_start({command=args})
            if !testing.expect(t,err==nil) { return false }
            state,wait_err:=os.process_wait(process)
            return testing.expect(t,wait_err==nil && state.exit_code==0)
        } else {
            mode:=u32(0o755) if writable else u32(0o555)
            if deny_read { mode=0o600 if writable else 0 }
            return testing.expect(t,os.chmod(path,transmute(os.Permissions)mode)==nil)
        }
    }

    persistence_fixture :: proc(t:^testing.T,home:string) -> string {
        root:=e.join_path(home,"project")
        testing.expect(t,os.make_directory_all(root)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package sample\nhelper :: proc() {}\nrun :: proc() { helper(); p:=new(int); free(p) }\n")==nil)
        return root
    }

    @test
    session_only_exploration_and_save_recovery :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        other:=e.join_path(home,"other"); testing.expect(t,os.make_directory_all(other)==nil)
        if !fixture_writable(t,root,false) { return }
        defer fixture_writable(t,root,true)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        if !testing.expect(t,a.persistence.session_only && persistence_notice(a)!="") { return }
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        testing.expect(t,allow_editor_leave(a) && !os.exists(e.metadata_dir(root)))
        entry:=e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        if !testing.expect(t,entry!=nil && a.cleanup_review.ready) { return }
        a.view_mode=.Source; open_source(a,entry.source)
        testing.expect(t,a.source_view_content.available && strings.contains(a.source_text,"helper"))
        a.canvas={0,0,800,600}; a.view_mode=.VisualCode; open_body(a,entry)
        testing.expect(t,a.viewing && len(a.view.nodes)>0)
        store_view(a)
        testing.expect(t,!a.dirty && allow_editor_leave(a),"Browsing alone should not require discarding edits")
        body_key:=strings.clone(projected_layout_key(a))
        a.view.pan={123,456}; a.dirty=true; store_view(a)
        a.view_mode=.Relationships; open_relations(a,.Call,entry.key)
        testing.expect(t,a.viewing && a.relation_focus==entry.key && len(a.view.nodes)>0)
        e.annotation(&a.project,entry.key).notes="keep me"; a.dirty=true
        save_workspace(a)
        testing.expect(t,a.dirty && a.persistence.document_failed && a.pending_catalog_root=="" && !strings.contains(a.status,"saved"))
        testing.expect(t,!allow_editor_leave(a) && !open_project_directory(a,other))
        testing.expect(t,a.root==root && e.annotation(&a.project,entry.key).notes=="keep me")
        testing.expect(t,!os.exists(e.metadata_dir(root)) && !os.exists(e.metadata_dir(home)) &&
                         !os.exists(e.metadata_dir(a.settings_root)) && !os.exists(e.metadata_dir(other)))
        if !fixture_writable(t,root,true) { return }
        save_workspace(a)
        await_catalog_export(t,a)
        testing.expect(t,!a.dirty && persistence_notice(a)=="" && os.exists(e.join_path(e.metadata_dir(root),"catalog.json")))
        p,msg:=load_exploration_workspace(root)
        testing.expect(t,msg=="" && e.annotation(&p,entry.key).notes=="keep me")
        restored:e.Graph
        testing.expect(t,e.apply_layout(&p,body_key,&restored) && restored.pan==e.Vec2{123,456})
        refresh_index(a); await_reindexed_memory(t,a)
        // Memory finishes its own cache write before becoming ready, but it
        // can use the catalog preview while the index worker is still saving.
        if !testing.expect(t,a.index_job!=nil && a.catalog==&a.index_job.catalog) { return }
        thread.join(a.index_job.worker)
        testing.expect_value(t,a.index_job.exit_code,0)
        testing.expect_value(t,a.index_job.cache_error,"")
        testing.expect(t,!a.persistence.memory_failed)
        testing.expect(t,os.exists(editor_index_cache_path(a)) && os.exists(editor_memory_cache_path(a)))
        testing.expect(t,open_project_directory(a,other) && !a.persistence.session_only)
    }

    @test
    session_only_reads_caches_without_replacing_them :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        first:=switch_test_open(t,home,root); await_reindexed_memory(t,first)
        paths:=[2]string{editor_index_cache_path(first),editor_memory_cache_path(first)}
        switch_test_close(first)
        previous:[2][]u8
        for path,i in paths { previous[i],_=os.read_entire_file(path,context.allocator); testing.expect(t,len(previous[i])>0) }
        dir:=e.metadata_dir(root)
        if !fixture_writable(t,dir,false) { return }
        defer fixture_writable(t,dir,true)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.index_job.read_only_cache && a.catalog.syntax_pending)
        await_reindexed_memory(t,a); testing.expect(t,a.cleanup_review.cache_hit)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package sample\nchanged :: proc() {}\n")==nil)
        refresh_index(a); await_reindexed_memory(t,a)
        testing.expect(t,!a.cleanup_review.cache_hit && e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::changed"))!=nil)
        for path,i in paths { data,_:=os.read_entire_file(path,context.allocator); testing.expect(t,string(data)==string(previous[i])) }
        ensure_editor_tab(a); a.persistence.workspace_dirty=true
        testing.expect(t,!allow_editor_leave(a) && a.persistence.workspace_dirty)
        other:=e.join_path(home,"other"); testing.expect(t,os.make_directory_all(other)==nil)
        testing.expect(t,open_project_directory(a,other,proc(reason:string)->bool { return reason!="" }))
        testing.expect(t,a.root==other && persistence_notice(a)=="" && !a.persistence.workspace_dirty)
    }

    @test
    session_only_denied_scope_prevents_unverified_export :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        path:=analysis_scope_path(root)
        testing.expect(t,os.make_directory_all(e.metadata_dir(root))==nil && os.write_entire_file(path,"{}")==nil)
        if !fixture_writable(t,path,false,deny_read=true) { return }
        defer fixture_writable(t,path,true,deny_read=true)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        if !testing.expect(t,a.index_job!=nil && a.persistence.scope_unreadable) { return }
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        save_workspace(a)
        testing.expect(t,strings.contains(a.status,"Could not save") && !os.exists(catalog_save_path(root)))
        if !fixture_writable(t,path,true,deny_read=true) { return }
        refresh_index(a); await_reindexed_memory(t,a); save_workspace(a)
        await_catalog_export(t,a)
        testing.expect(t,!a.persistence.scope_unreadable && os.exists(catalog_save_path(root)))
    }

    @test
    session_only_unreadable_document_requires_reload :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        p:=e.new_project(); e.annotation(&p,"original").notes="protected"
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        path:=e.project_path(root)
        if !fixture_writable(t,path,false,deny_read=true) { return }
        defer fixture_writable(t,path,true,deny_read=true)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a)
        testing.expect(t,a.protected_project && a.cleanup_review.ready && allow_editor_leave(a))
        if !fixture_writable(t,path,true,deny_read=true) { return }
        testing.expect(t,save_editor(a)!="" && !os.exists(e.join_path(e.metadata_dir(root),"layout.json")))
        testing.expect(t,open_project_directory(a,root) && !a.protected_project && e.annotation(&a.project,"original").notes=="protected")
    }

    @test
    session_only_partial_workspace_failure_keeps_layout_dirty :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        path:=editor_workspace_path(a)
        testing.expect(t,os.make_directory_all(path)==nil)
        graph_sidebar_set_open(a,true)
        e.annotation(&a.project,"note").notes="saved independently"; a.dirty=true
        save_workspace(a)
        testing.expect(t,!a.dirty && a.persistence.workspace_failed && a.persistence.workspace_dirty && !allow_editor_leave(a))
        p,msg:=load_exploration_workspace(root)
        testing.expect(t,msg=="" && e.annotation(&p,"note").notes=="saved independently")
        testing.expect(t,os.remove(path)==nil)
        testing.expect(t,allow_editor_leave(a) && !a.persistence.workspace_dirty && persistence_notice(a)=="")
        data,err:=os.read_entire_file(path,context.allocator)
        testing.expect(t,err==nil && strings.contains(string(data),"graph_sidebar_open"))
    }

    @test
    cache_save_error_survives_scratch_release :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t)
        if !testing.expect(t,os.make_directory_all(root)==nil) { return }
        blocked:=e.join_path(root,"blocked")
        if !testing.expect(t,os.write_entire_file(blocked,"obstruction")==nil) { return }
        path:=e.join_path(blocked,"index.bin")
        c:e.Catalog; state:=e.Index_State{catalog=&c}
        storage:[8192]u8; owner:mem.Arena; mem.arena_init(&owner,storage[:])
        message:string
        {
            context.allocator=mem.arena_allocator(&owner)
            message=e.save_index_cache(&state,path,0)
        }
        // Check ownership without dereferencing a potentially expired string.
        base:=uintptr(&storage[0]); address:=uintptr(raw_data(message))
        testing.expect(t,len(message)>0 && address>=base && address+uintptr(len(message))<=base+size_of(storage))
    }

    @test
    session_only_cache_failure_does_not_block_saving :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        testing.expect(t,os.make_directory_all(e.metadata_dir(root))==nil)
        testing.expect(t,os.write_entire_file(e.project_cache_dir(root),"obstruction")==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a); ensure_editor_tab(a); thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.persistence.index_failed && a.persistence.memory_failed && !a.persistence.session_only)
        key:=e.cat(a.catalog.root,"::run")
        e.annotation(&a.project,key).notes="still saved"; a.dirty=true; save_workspace(a)
        testing.expect(t,!a.dirty && !a.persistence.document_failed && !a.persistence.workspace_failed && allow_editor_leave(a))
        p,msg:=load_exploration_workspace(root)
        testing.expect(t,msg=="" && e.annotation(&p,key).notes=="still saved")
    }
}
