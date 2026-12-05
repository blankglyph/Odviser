package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    draft_test_open :: proc(t:^testing.T,home,root:string)->^Editor {
        a:=switch_test_open(t,home,root)
        await_reindexed_memory(t,a); ensure_editor_tab(a)
        a.tabs.items[a.tabs.active].map_kind=.MemoryOverview
        return a
    }

    draft_test_select :: proc(t:^testing.T,a:^Editor,name:string)->int {
        i:=tracking_test_warning(a,name)
        if !testing.expect(t,i>=0) { return -1 }
        v:=&a.cleanup_review
        memory_switch_list(v,memory_warning_section(v.overview.warnings[i].kind))
        memory_list_choose(v,Memory_List_Row{item=i},"")
        memory_reviews_load(a)
        return i
    }

    @test
    memory_review_conflict_survives_save_and_refresh :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project")
        copy_test_project(TRACKING_FIXTURE,root)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        i:=draft_test_select(t,a,"skipped")
        if !testing.expect(t,memory_save_disposition(a,i,"Original",true)) { return }
        b:=draft_test_open(t,home,root); defer switch_test_close(b)
        j:=draft_test_select(t,b,"skipped")
        path_test_click(t,b,path_test_details,"Review finding",true)
        draft :: "B's unsaved review reason"
        text_set(&b.review_draft.reason,draft)
        testing.expect(t,memory_save_disposition(a,i,"A's revision",true))
        testing.expect(t,!memory_save_disposition(b,j,draft,true) && strings.contains(b.status,"changed"))
        v:=&b.cleanup_review
        want:=Memory_List_Filter{group=.Kind,level=.Possible,trace=.Incomplete,intentional_only=true}
        want.length=copy(want.bytes[:],"unmatched text")
        v.lists[.Warnings].filter=want; b.persistence.workspace_dirty=true
        save_workspace(b); await_catalog_export(t,b)
        testing.expect(t,strings.contains(b.status,"draft") && !b.dirty && !b.persistence.workspace_dirty)
        refresh_index(b); await_reindexed_memory(t,b)
        j=tracking_test_warning(b,"skipped")
        path_test_click(t,b,path_test_overview,"Procedures (")
        path_test_click(t,b,path_test_overview,"Review and export",true)
        path_test_click(t,b,path_test_overview,"Resume review",true)
        testing.expect(t,v.item==j && v.reviews.editor_open && v.overview_section==.Warnings)
        expect_review_preferences(t,b,want)
        testing.expect_value(t,text_get(&b.review_draft.reason),draft)
        testing.expect(t,b.review_draft.conflict && review_draft_matches(b,j))
        testing.expect(t,!memory_save_disposition(b,j,draft,true))
        dir,_:=memory_review_directory(b)
        path:=e.join_path(dir,memory_review_name(memory_review_key(b,j)))
        testing.expect(t,strings.contains(report_test_text(t,path),"A's revision"))
        path_test_click(t,b,path_test_details,"Reload latest review and keep draft",true)
        testing.expect(t,!b.review_draft.conflict && review_draft_pending(b))
        path_test_click(t,b,path_test_details,"Mark intentional",true)
        testing.expect(t,!review_draft_pending(b) && strings.contains(report_test_text(t,path),draft))
        // A second edit was never submitted before A changed the record.
        // Refresh must not silently adopt A's revision as the draft's base.
        path_test_click(t,b,path_test_details,"Review finding",true)
        text_set(&b.review_draft.reason,"another draft")
        testing.expect(t,reload_memory_review(a,i) && memory_save_disposition(a,i,draft,false))
        refresh_index(b); await_reindexed_memory(t,b)
        j=draft_test_select(t,b,"skipped")
        testing.expect(t,b.review_draft.conflict && !memory_save_disposition(b,j,"another draft",true))
        testing.expect(t,reload_memory_review(b,j) && text_get(&b.review_draft.reason)=="another draft")
        _,accepted:=memory_disposition(b,j)
        testing.expect(t,!accepted)
        path_test_click(t,b,path_test_details,"Discard draft",true)
        testing.expect(t,!review_draft_pending(b))
    }

    @test
    memory_review_draft_evidence_and_selection :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project")
        copy_test_project(TRACKING_FIXTURE,root)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        i:=draft_test_select(t,a,"skipped")
        testing.expect(t,begin_review_draft(a,i) && !review_draft_pending(a))
        // Once evidence is cached, draft ownership should require no further
        // arena storage, regardless of how many edits are abandoned.
        index:=&a.cleanup_review.index_arena
        pos,large,blocks:=index.current_pos,len(index.out_band_allocations),len(index.used_blocks)
        session:=a.session_arena.current_pos
        for _ in 0..<2000 {
            text_set(&a.review_draft.reason,"an abandoned edit")
            discard_review_draft(a)
            if !begin_review_draft(a,i) { testing.expect(t,false); return }
        }
        testing.expect(t,index.current_pos==pos && len(index.used_blocks)==blocks && len(index.out_band_allocations)==large)
        testing.expect(t,a.session_arena.current_pos==session)
        text_set(&a.review_draft.reason,"preserve this")
        other:=draft_test_select(t,a,"retained")
        testing.expect(t,!begin_review_draft(a,other) && !memory_save_disposition(a,other,"preserve this",true))
        memory_scope_apply(a,{kind=.Entry,entry=a.cleanup_review.overview.warnings[other].site.entry})
        memory_reviews_load(a)
        testing.expect(t,a.cleanup_review.reviews.editing==0 && review_draft_pending(a))
        memory_scope_apply(a,{})
        memory_reviews_load(a)
        testing.expect(t,review_draft_matches(a,i))
        path_test_click(t,a,path_test_overview,"Review and export",true)
        path_test_click(t,a,path_test_overview,"Resume review",true)
        testing.expect(t,a.cleanup_review.item==i && a.cleanup_review.reviews.editor_open)

        file:=e.join_path(root,"workload.odin")
        original:=report_test_text(t,file)
        changed,_:=strings.replace_all(original,"if enabled { p:=new(int,a)","if enabled { p:=new(u32,a)")
        testing.expect(t,changed!=original && os.write_entire_file(file,changed)==nil)
        refresh_index(a); await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        testing.expect(t,!review_draft_matches(a,i) && !memory_save_disposition(a,i,"preserve this",true))
        testing.expect(t,os.write_entire_file(file,"package sample\n")==nil)
        refresh_index(a); await_reindexed_memory(t,a); memory_reviews_load(a)
        testing.expect(t,tracking_test_warning(a,"skipped")== -1 && a.cleanup_review.reviews.editing==0)
        copied:Text_Buffer
        a.ui.editor.clipboard_user_data=&copied
        a.ui.editor.set_clipboard=proc(data:rawptr,text:string)->bool { text_set((^Text_Buffer)(data),text); return true }
        main_menu_run(a,.CopyReviewDraft)
        testing.expect_value(t,text_get(&copied),"preserve this")
        testing.expect(t,os.write_entire_file(file,original)==nil)
        append(&a.project.config.defines,"DRAFT_CHECK=true")
        refresh_index(a); await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        testing.expect(t,!review_draft_matches(a,i))
        clear(&a.project.config.defines)
        refresh_index(a); await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        testing.expect(t,review_draft_matches(a,i) && text_get(&a.review_draft.reason)=="preserve this")
        // A different candidate count must not be rebound to the same hash.
        a.review_draft.instances+=1
        testing.expect(t,!memory_save_disposition(a,i,"preserve this",true))
        testing.expect(t,!os.exists(e.join_path(e.metadata_dir(root),"memory-reviews")))
    }

    @test
    memory_review_draft_leave_and_retry :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"project"); other:=e.join_path(home,"copy")
        copy_test_project(TRACKING_FIXTURE,root); copy_test_project(root,other)
        a:=draft_test_open(t,home,root); defer switch_test_close(a)
        i:=draft_test_select(t,a,"skipped")
        testing.expect(t,begin_review_draft(a,i))
        text_set(&a.review_draft.reason,"retry after permissions")
        dir,_:=memory_review_directory(a)
        if !testing.expect(t,os.make_directory_all(dir)==nil) || !fixture_writable(t,dir,false) { return }
        testing.expect(t,!memory_save_disposition(a,i,text_get(&a.review_draft.reason),true))
        testing.expect(t,review_draft_pending(a) && !a.review_draft.conflict)
        if !fixture_writable(t,dir,true) { return }
        dismiss_cleanup_review(&a.cleanup_review)
        service_memory_preload(a)
        if !testing.expect(t,a.cleanup_review.pending!=nil) { return }
        thread.join(a.cleanup_review.pending.worker)
        await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        testing.expect(t,review_draft_matches(a,i) && text_get(&a.review_draft.reason)=="retry after permissions")
        testing.expect(t,memory_save_disposition(a,i,text_get(&a.review_draft.reason),true))
        testing.expect(t,begin_review_draft(a,i) && !review_draft_pending(a))
        testing.expect(t,allow_editor_leave(a,proc(_:string)->bool { return false }))
        text_set(&a.review_draft.reason,"")
        testing.expect(t,!memory_save_disposition(a,i,"",true) && review_draft_pending(a))
        text_set(&a.review_draft.reason,"leave unsaved")
        testing.expect(t,!memory_save_disposition(a,i,"retry after permissions",false))
        refresh_index(a)
        testing.expect(t,strings.contains(save_editor_on_leave(a),"review draft"))
        testing.expect(t,!allow_editor_leave(a,proc(_:string)->bool { return false }))
        testing.expect(t,!open_project_directory(a,other,proc(_:string)->bool { return false }))
        testing.expect(t,a.root==root && text_get(&a.review_draft.reason)=="leave unsaved")
        testing.expect(t,open_project_directory(a,other,proc(msg:string)->bool { return strings.contains(msg,"review draft") }))
        testing.expect(t,!review_draft_pending(a) && a.review_draft.reason.length==0)
        await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        _,accepted:=memory_disposition(a,i)
        testing.expect(t,!accepted)
        testing.expect(t,open_project_directory(a,root)); await_reindexed_memory(t,a)
        i=draft_test_select(t,a,"skipped")
        record,ok:=memory_disposition(a,i)
        testing.expect(t,ok && record.reason=="retry after permissions" && !review_draft_pending(a))
    }
}
