package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    @test
    project_root_replaced_during_index_and_save :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:^Editor; defer if a!=nil { switch_test_close(a) }
        {
            sync.mutex_lock(&e.index_writer_mutex); defer sync.mutex_unlock(&e.index_writer_mutex)
            a=switch_test_open(t,home,root)
            job:=a.index_job
            for !e.job_preview_ready(job) && !e.job_done(job) { thread.yield() }
            if !testing.expect(t,e.job_preview_ready(job) && !e.job_done(job)) { return }
            save_workspace(a)
            if !testing.expect(t,a.catalog_export!=nil && a.pending_catalog_root==root) { return }
            thread.join(a.catalog_export.worker)
            // Simulate a filesystem without notifications. Both workers have
            // handed off their guards. Windows watchers can prevent a rename.
            e.destroy_source_guard(&job.source_guard); e.destroy_source_guard(&job.scope_guard)
            e.destroy_source_guard(&a.catalog_export.guard)
            if !testing.expect(t,os.rename(root,e.join_path(home,"original"))==nil) { return }
            _=persistence_fixture(t,home)
        }
        thread.join(a.index_job.worker)
        testing.expect(t,a.index_job.cache_error!="")
        testing.expect(t,save_editor_on_leave(a)!="" && a.pending_catalog_root=="")
        service_index_job(a)
        testing.expect(t,a.catalog==nil && a.index_job==nil && !os.exists(e.metadata_dir(root)))
    }

    @test
    project_root_recreated_and_explicit_discard :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a); thread.join(a.index_job.worker)
        e.annotation(&a.project,"note").notes="saved"; a.dirty=true
        testing.expect_value(t,save_editor(a),"")
        document:=exploration_test_bytes(t,e.project_path(root))
        e.annotation(&a.project,"note").notes="private"; a.dirty=true
        testing.expect_value(t,e.write_metadata_file(analysis_scope_path(root),transmute([]u8)string("{")),"")
        refresh_index(a)
        if !testing.expect(t,os.remove_all(root)==nil) { return }
        _=persistence_fixture(t,home)
        testing.expect_value(t,e.write_metadata_file(e.project_path(root),transmute([]u8)document),"")
        // Identical path, source, and document revision. Only the root differs.
        testing.expect(t,!open_project_directory(a,root,proc(_:string)->bool { return false }))
        testing.expect(t,a.dirty && e.annotation(&a.project,"note").notes=="private")
        testing.expect(t,open_project_directory(a,root,proc(msg:string)->bool { return strings.contains(msg,e.ROOT_CHANGED) }))
        testing.expect(t,!a.dirty && e.annotation(&a.project,"note").notes=="saved")
        testing.expect_value(t,exploration_test_bytes(t,e.project_path(root)),document)
    }

    @test
    project_root_pinned_during_publication :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        moved:=e.join_path(home,"moved")
        owner:=e.capture_project_root(root); defer e.release_project_root(&owner)
        {
            parent,err:=e.metadata_parent(owner,e.project_path(root),true)
            if !testing.expect_value(t,err,"") { return }
            defer e.close_directory_handle(parent)
            when ODIN_OS==.Windows {
                testing.expect(t,os.rename(root,moved)!=nil)
            } else {
                testing.expect(t,os.rename(root,moved)==nil)
                _=persistence_fixture(t,home)
                file,failure:=e.open_metadata_at(parent,"private.tmp",true)
                if !testing.expect_value(t,failure,"") { return }
                os.close(file)
                testing.expect(t,os.exists(e.join_path(e.metadata_dir(moved),"private.tmp")))
                testing.expect(t,!os.exists(e.metadata_dir(root)))
            }
        }
        when ODIN_OS==.Windows { testing.expect(t,os.rename(root,moved)==nil) }
        testing.expect(t,!e.project_root_current(owner))
    }

    @test
    project_root_worker_and_staged_export :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        moved:=e.join_path(home,"moved")
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a); ensure_editor_tab(a); thread.join(a.index_job.worker)
        owner:=a.persistence.owner
        tmp,err:=stage_exploration_catalog(root,a.catalog,owner)
        if !testing.expect_value(t,err,"") { return }
        save_workspace(a)
        testing.expect(t,a.pending_catalog_root==root)
        testing.expect_value(t,e.write_metadata_file(analysis_scope_path(root),transmute([]u8)string("{")),"")
        refresh_index(a)
        if !testing.expect(t,a.index_job==nil && os.rename(root,moved)==nil) { return }
        // Use an identical source fixture. A source hash cannot distinguish these roots.
        _=persistence_fixture(t,home)
        testing.expect(t,save_editor_on_leave(a)!="" && a.pending_catalog_root=="")
        testing.expect(t,!os.exists(e.metadata_dir(root)))

        // Dispatch the captured worker inputs after replacement, so the result
        // is independent of thread timing and notification support.
        job:=e.start_job(.Index,root,a.project.config,cache_path=e.index_cache_path(root),owner=owner)
        thread.join(job.worker)
        testing.expect(t,job.cache_error!="" && !os.exists(e.metadata_dir(root)))
        e.destroy_job(job)
        idx:e.Cleanup_Index; overview:e.Memory_Overview
        testing.expect(t,!e.save_memory_cache(e.memory_cache_path(root,false),1,&idx,&overview,owner=owner))
        testing.expect(t,!os.exists(e.metadata_dir(root)))
        testing.expect(t,os.make_directory(e.metadata_dir(root))==nil)
        testing.expect(t,os.write_entire_file(tmp,"unrelated temporary file")==nil)
        testing.expect(t,publish_catalog_export(root,tmp,owner)!="" && !e.remove_metadata(tmp,owner))
        testing.expect(t,os.exists(tmp) && !os.exists(e.join_path(e.metadata_dir(root),"catalog.json")))
        // Reopening the same spelling must actually install the incoming root.
        testing.expect(t,open_project_directory(a,root))
        testing.expect(t,e.project_root_current(a.persistence.owner))
        await_reindexed_memory(t,a)
        testing.expect_value(t,save_editor(a),"")
        testing.expect(t,os.exists(e.project_path(root)))
    }

    @test
    project_root_metadata_reset_and_relocation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        moved:=e.join_path(home,"moved")
        a:=switch_test_open(t,home,root)
        await_reindexed_memory(t,a); ensure_editor_tab(a); thread.join(a.index_job.worker)
        testing.expect(t,os.remove_all(e.metadata_dir(root))==nil)
        e.annotation(&a.project,"note").notes="original"; a.dirty=true
        testing.expect_value(t,save_editor(a),"")
        switch_test_close(a)
        if !testing.expect(t,os.rename(root,moved)==nil) { return }
        _=persistence_fixture(t,home)
        b:=switch_test_open(t,home,moved); defer switch_test_close(b)
        c:=switch_test_open(t,home,root); defer switch_test_close(c)
        testing.expect_value(t,e.annotation(&b.project,"note").notes,"original")
        testing.expect_value(t,e.annotation(&c.project,"note").notes,"")
        e.annotation(&c.project,"note").notes="independent"
        testing.expect_value(t,save_editor(c),"")
        testing.expect_value(t,save_editor(b),"")
        original,_:=e.load_project(moved)
        other,_:=e.load_project(root)
        testing.expect_value(t,e.annotation(&original,"note").notes,"original")
        testing.expect_value(t,e.annotation(&other,"note").notes,"independent")
    }

    @test
    project_root_replacement_preserves_unsaved_notes :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for saved in ([]bool{false,true}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            moved:=e.join_path(home,"renamed")
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            await_reindexed_memory(t,a); ensure_editor_tab(a); thread.join(a.index_job.worker)
            if saved { testing.expect_value(t,save_editor(a),"") }
            key:=e.cat(a.catalog.root,"::run")
            e.annotation(&a.project,key).notes="private note for A"; a.dirty=true
            // A failed refresh releases the Windows source watcher.
            testing.expect_value(t,e.write_metadata_file(analysis_scope_path(root),transmute([]u8)string("{")),"")
            refresh_index(a)
            if !testing.expect(t,a.index_job==nil && os.rename(root,moved)==nil) { return }
            if !testing.expect(t,save_editor_on_leave(a)!="" && a.dirty && !os.exists(root)) { return }
            testing.expect(t,os.make_directory(root)==nil)
            testing.expect(t,os.write_entire_file(e.join_path(root,"other.odin"),"package other\n")==nil)
            save_workspace(a)
            testing.expect(t,a.dirty && strings.contains(a.status,"project") && !os.exists(e.metadata_dir(root)))
            testing.expect(t,save_analysis_exclusion(a,"",true)!="" && save_editor_workspace(a)!="")
            testing.expect(t,!open_project_directory(a,root,proc(_:string)->bool { return false }))
            testing.expect(t,a.dirty && e.annotation(&a.project,key).notes=="private note for A")
            testing.expect(t,!os.exists(e.metadata_dir(root)))
            // Restore the original directory and retry without discarding edits.
            testing.expect(t,os.rename(root,e.join_path(home,"other"))==nil && os.rename(moved,root)==nil)
            testing.expect_value(t,save_editor_on_leave(a),"")
            testing.expect(t,!a.dirty && os.exists(e.project_path(root)))
        }
    }
}
