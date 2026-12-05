package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"
import sample "../../tests/fixtures/memory_runtime"

when ODIN_TEST {
    @test
    session_save_allocations_expire :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        other:=persistence_fixture(t,e.join_path(home,"other"))
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        a.edit_notes.length=1500
        for &b in a.edit_notes.bytes { b='x' }
        for i in 0..<2*DOCUMENT_COMPACT_EDITS+1 {
            compact_document_if_due(a)
            a.edit_notes.bytes[0]=u8('a'+i%26)
            edit_annotation_text(a,&e.annotation(&a.project,"run").notes,&a.edit_notes)
        }
        testing.expect(t,a.document_edits==1 && a.dirty)
        testing.expect_value(t,save_editor(a),"")
        large:=len(a.session_arena.out_band_allocations)
        blocks:=len(a.session_arena.used_blocks)
        for _ in 0..<5 { testing.expect_value(t,save_editor(a),"") }
        testing.expect(t,len(a.session_arena.out_band_allocations)==large && len(a.session_arena.used_blocks)==blocks)
        saved,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && e.annotation(&saved,"run").notes==text_get(&a.edit_notes))
        // Simulate discarded paths and tab state with a large session allocation.
        _=make([]u8,2*a.session_arena.block_size)
        testing.expect(t,open_project_directory(a,other) && len(a.session_arena.out_band_allocations)==0)
        if !testing.expect(t,open_project_directory(a,root) && len(e.annotation(&a.project,"run").notes)==1500) { return }
        // The menu must survive replacement of the directly loaded document,
        // then supply a path that survives teardown of the current session.
        a.document_compact_due=true
        compact_document_if_due(a)
        if !testing.expect(t,!a.document_compact_due && len(a.recent_projects)>=2) { return }
        testing.expect(t,same_path(a.root,root) && same_path(a.recent_projects[1].root,other))
        testing.expect(t,open_project_directory(a,a.recent_projects[1].root) && same_path(a.root,other))
    }

    @test
    simultaneous_workspace_and_tracking_writers :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) { await_reindexed_memory(t,editor); ensure_editor_tab(editor); tracking_restore(editor) }
        a.left_width=321; b.left_width=432
        a.persistence.workspace_dirty=true; b.persistence.workspace_dirty=true
        first:=tracking_test_write(t,e.join_path(home,"a"),sample.observe("first",false))
        second:=tracking_test_write(t,e.join_path(home,"b"),sample.observe("second",false))
        for tracking in ([]bool{false,true}) {
            Writer :: struct { editor:^Editor, gate:sync.Barrier, path:string, tracking,won,conflict:bool }
            w:=Writer{editor=b,path=second,tracking=tracking}; sync.barrier_init(&w.gate,2)
            worker:=thread.create(proc(th:^thread.Thread) {
                w:=(^Writer)(th.data)
                scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch); defer mem.dynamic_arena_destroy(&scratch)
                context.allocator=mem.dynamic_arena_allocator(&scratch)
                sync.barrier_wait(&w.gate)
                if w.tracking {
                    w.won=tracking_import(w.editor,w.path)
                    w.conflict=strings.contains(w.editor.status,"changed")
                } else {
                    err:=save_editor_workspace(w.editor)
                    w.won=err==""; w.conflict=strings.contains(err,"changed")
                }
            })
            worker.data=&w; thread.start(worker)
            sync.barrier_wait(&w.gate)
            won,conflict:bool
            if tracking { won=tracking_import(a,first); conflict=strings.contains(a.status,"changed") }
            else { err:=save_editor_workspace(a); won=err==""; conflict=strings.contains(err,"changed") }
            thread.join(worker); thread.destroy(worker)
            testing.expect(t,won!=w.won && won==w.conflict && conflict==w.won)
            if tracking {
                dest,_:=tracking_path(a)
                testing.expect(t,report_test_text(t,dest)==report_test_text(t,first if won else second))
            } else {
                testing.expect(t,a.persistence.workspace_dirty==w.won && b.persistence.workspace_dirty==won)
                c:=switch_test_open(t,home,root); defer switch_test_close(c)
                testing.expect(t,c.left_width==(321 if won else 432))
            }
        }
    }

    @test
    memory_preferences_survive_reindex_and_save :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        v:=&a.cleanup_review
        v.lists[.Warnings].filter.group=.File; v.show_limits=true
        text_set(&v.channel_filter,"jobs"); a.persistence.workspace_dirty=true
        refresh_index(a); await_reindexed_memory(t,a)
        testing.expect(t,v.lists[.Warnings].filter.group==.File && v.show_limits && text_get(&v.channel_filter)=="jobs")
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        await_reindexed_memory(t,b)
        testing.expect(t,b.cleanup_review.lists[.Warnings].filter.group==.File && b.cleanup_review.show_limits)
    }

    @test
    workspace_stale_preferences_and_navigation :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) { await_reindexed_memory(t,editor); ensure_editor_tab(editor) }
        a.left_width=401; a.persistence.workspace_dirty=true
        testing.expect_value(t,save_editor_workspace(a),"")
        path:=editor_workspace_path(a); first:=exploration_test_bytes(t,path)
        // A closing window with only navigation changes should leave quietly.
        text_set(&b.query,"run")
        testing.expect_value(t,save_editor_on_leave(b),"")
        testing.expect(t,exploration_test_bytes(t,path)==first)
        b.left_width=355; b.persistence.workspace_dirty=true
        testing.expect(t,strings.contains(save_editor_workspace(b),"changed") && b.persistence.workspace_dirty)
        testing.expect(t,!allow_editor_leave(b,proc(_:string)->bool {return false}))
        testing.expect(t,exploration_test_bytes(t,path)==first)
        // Reopening to discard only the workspace draft must retain a note
        // published by the leave operation after the incoming read.
        e.annotation(&b.project,"run").notes="saved on leave"; b.dirty=true
        if !testing.expect(t,open_project_directory(b,root,proc(_:string)->bool {return true})) { return }
        testing.expect(t,b.left_width==401 && e.annotation(&b.project,"run").notes=="saved on leave")
        testing.expect_value(t,save_editor(b,include_workspace=false),"")
    }

    @test
    relationship_preference_save_failure :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        switch_view_mode(a,.Relationships); open_relations(a,.Call)
        a.persistence.workspace_dirty=false
        set_relationship_filters(a,{.Call})
        testing.expect(t,a.persistence.workspace_dirty)
        path:=editor_workspace_path(a)
        if !testing.expect(t,os.make_directory_all(path)==nil) { return }
        testing.expect(t,!allow_editor_leave(a,proc(_:string)->bool { return false }) && a.persistence.workspace_dirty)
        testing.expect(t,os.remove(path)==nil)
        testing.expect_value(t,save_editor_workspace(a),"")
        testing.expect(t,!a.persistence.workspace_dirty)
    }

    @test
    tracking_conflicting_replacements :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=report_test_workspace(t)
        a:=report_test_open(TRACKING_FIXTURE,root); defer report_test_close(a)
        b:=report_test_open(root,root); defer report_test_close(b)
        tracking_restore(a); tracking_restore(b)
        snapshot:=sample.observe("first",false)
        path:=tracking_test_write(t,root,snapshot)
        if !testing.expect(t,tracking_import(a,path)) { return }
        dest,_:=tracking_path(a); first:=report_test_text(t,dest)
        snapshot.run="second"; _=tracking_test_write(t,root,snapshot)
        testing.expect(t,!tracking_import(b,path) && strings.contains(b.status,"changed"))
        testing.expect(t,b.cleanup_review.tracking.overlay==nil && report_test_text(t,dest)==first)
        tracking_reload(b)
        if !testing.expect(t,b.cleanup_review.tracking.overlay!=nil && !b.cleanup_review.tracking.conflict) { return }
        previous:=b.cleanup_review.tracking.overlay
        testing.expect(t,tracking_import(a,path))
        snapshot.run="third"; _=tracking_test_write(t,root,snapshot)
        testing.expect(t,!tracking_import(b,path) && b.cleanup_review.tracking.overlay==previous)
        testing.expect(t,tracking_import(b,dest) && tracking_import(b,path))
        testing.expect(t,os.remove(dest)==nil && !tracking_import(b,path) && !os.exists(dest))
        tracking_reload(b)
        testing.expect(t,b.cleanup_review.tracking.overlay==nil && tracking_import(b,path))
        saved:=b.cleanup_review.tracking.overlay
        testing.expect(t,os.write_entire_file(dest,"{")==nil && !tracking_import(b,path))
        tracking_reload(b)
        testing.expect(t,b.cleanup_review.tracking.overlay==saved && report_test_text(t,dest)=="{")
        testing.expect(t,tracking_import(b,path))
    }
}
