package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:testing"
import "core:thread"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    @test
    recent_selection_shows_target_before_switch :: proc(t:^testing.T) {
        a:=new(Editor); defer free(a)
        ctx:=&a.ui; ui.init(ctx,nil,nil); defer ui.destroy(ctx)
        ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
        ctx.text_height=proc(_:ui.Font)->i32 { return 16 }
        append(&a.recent_projects,Startup_Project_Selection{root="first"},Startup_Project_Selection{root="second"})
        for keyboard in ([]bool{false,true}) {
            a.popup=.MainMenu; a.main_menu.keyboard=keyboard; a.main_menu.recent_selected=1
            a.pending_recent=nil
            for fresh in ([]bool{true,false}) {
                if !keyboard && !fresh {
                    ui.input_mouse_down(ctx,40,80,.LEFT); ui.input_mouse_up(ctx,40,80,.LEFT)
                }
                ui.begin(ctx)
                recent_menu_ui(a,{10,10,420,110},fresh,keyboard,800,600)
                ui.end(ctx)
                if fresh { testing.expect(t,a.pending_recent==nil && !map_test_text(a,"Opening second…")) }
            }
            choice,ok:=a.pending_recent.?
            testing.expect(t,ok && choice.root=="second" && map_test_text(a,"Opening second…"))
        }
    }

    switch_test_open :: proc(t:^testing.T,home,root:string) -> ^Editor {
        a:=new(Editor); initialize_editor_workspace(a)
        a.local_root=home; a.settings_root=e.join_path(home,"settings"); a.root=root
        a.selection=make(map[e.Id]bool)
        // Match the application. A test arena cannot free individual backing
        // blocks when repeated reanalysis and switches retire editor storage.
        heap:=runtime.heap_allocator()
        mem.dynamic_arena_init(&a.session_arena,heap,heap)
        mem.dynamic_arena_init(&a.view_arena,heap,heap)
        mem.dynamic_arena_init(&a.generated_arena,heap,heap)
        ui.init(&a.ui,nil,nil)
        a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
        a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
        testing.expect_value(t,prepare_editor_project(a),"")
        testing.expect(t,install_project(a,a.project))
        apply_project_defaults(a); refresh_index(a); load_editor_workspace(a)
        return a
    }

    switch_test_close :: proc(a:^Editor) {
        release_editor_workspace(a); ui.destroy(&a.ui)
        release_document_arena(a); delete(a.status_owned,runtime.default_context().allocator)
        mem.dynamic_arena_destroy(&a.view_arena); mem.dynamic_arena_destroy(&a.generated_arena)
        mem.dynamic_arena_destroy(&a.session_arena)
    }

    @test
    recent_folder_renamed_while_menu_is_open :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        current,old,moved:=e.join_path(home,"current"),e.join_path(home,"old"),e.join_path(home,"moved")
        if !testing.expect(t,os.make_directory_all(current)==nil && os.make_directory_all(old)==nil) { return }
        a:=switch_test_open(t,home,current); defer switch_test_close(a)
        if !testing.expect_value(t,remember_startup_project(a),"") { return }
        if !testing.expect_value(t,update_project_history(a,Startup_Project_Selection{root=old}),"") { return }
        open_main_menu(a,.File,true)
        if !testing.expect(t,len(a.recent_projects)==2 && a.recent_projects[0].root==old) { return }
        job:=a.index_job
        a.pending_recent=a.recent_projects[0]; close_popup(a)
        if !testing.expect(t,os.rename(old,moved)==nil) { return }
        service_pending_project_open(a)
        testing.expect(t,a.pending_recent==nil && a.root==current && a.index_job==job && !os.exists(old))
        testing.expect(t,len(a.recent_projects)==1 && a.recent_projects[0].root==current)
        if !testing.expect(t,a.popup==.MissingProject && a.folder_path==old) { return }
        draw :: proc(a:^Editor) { popup_ui(a,800,600) }
        testing.expect(t,memory_overview_click_text(a,draw,"Locate folder…",true))
        testing.expect(t,map_test_text(a,"Folder not found") && a.popup==.None && a.open_project_at==home)
        if !testing.expect(t,open_project_directory(a,moved),a.status) { return }
        saved:=read_recent_projects(a.settings_root)
        testing.expect(t,len(saved)==2 && saved[0].root==moved && saved[1].root==current)
    }

    // Keep the worker live until the editor requests retirement. A real index
    // publishes its catalog first, so Memory can be reading it during the switch.
    switch_test_job :: proc(a:^Editor,kind:e.Job_Kind,retired:^bool) -> ^e.Job {
        heap:=runtime.default_context().allocator
        j:=new(e.Job,heap); mem.dynamic_arena_init(&j.arena,heap,heap)
        context.allocator=mem.dynamic_arena_allocator(&j.arena)
        j.kind=kind; j.root=a.root; j.config=e.resolved_config(a.root,a.project.config)
        if kind==.Index { e.begin_source_guard(&j.source_guard,j.root,&j.config,&j.scope_guard) }
        State :: struct { job:^e.Job, retired:^bool }
        state:=new(State); state^={j,retired}
        j.worker=thread.create(proc(worker:^thread.Thread) {
            s:=(^State)(worker.data); job:=s.job
            context.allocator=mem.dynamic_arena_allocator(&job.arena)
            if job.kind==.Index { e.build_catalog_into(&job.catalog,job.root,&job.config,job,"",&job.syntax) }
            for !e.is_stopping(job) { thread.yield() }
            s.retired^=true
        })
        j.worker.data=state; thread.start(j.worker)
        return j
    }

    @test
    project_switch_retires_workers_and_preserves_unrestored_workspace :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        first,second:=e.join_path(home,"first"),e.join_path(home,"second")
        for dir in ([]string{first,second}) {
            if !testing.expect(t,os.make_directory_all(dir)==nil) { return }
        }
        if !testing.expect(t,os.write_entire_file(e.join_path(first,"main.odin"),"package sample\nold :: proc() { _=new(int) }\n")==nil) { return }
        if !testing.expect(t,os.write_entire_file(e.join_path(second,"main.odin"),"package sample\nfresh :: proc() {}\n")==nil) { return }
        a:=switch_test_open(t,home,first); defer switch_test_close(a)
        e.destroy_job(a.index_job)
        index_retired,process_retired,scan_retired:bool
        a.index_job=switch_test_job(a,.Index,&index_retired)
        for !e.job_preview_ready(a.index_job) { thread.yield() }
        service_index_job(a); ensure_editor_tab(a)
        a.process_job=switch_test_job(a,.Check,&process_retired)
        a.scan_job=switch_test_job(a,.Scan,&scan_retired)
        a.process_reported=true; a.scan_for_focus=true; a.syntax_retry=true; a.pending_catalog_root=a.root
        a.pending_index_edit.name="old"; a.source_links.catalog=a.catalog
        a.source_memory.catalog=a.catalog; a.source_memory.pending=17
        text_set(&a.query,"first-search")
        prepare_cleanup_review(a,preload=true)
        if !testing.expect(t,a.cleanup_review.pending!=nil && !e.job_done(a.index_job)) { return }
        if !testing.expect(t,open_project_directory(a,second),a.status) { return }
        testing.expect(t,index_retired && process_retired && scan_retired)
        testing.expect(t,a.catalog==nil && a.process_job==nil && a.scan_job==nil && !a.process_reported && !a.scan_for_focus)
        testing.expect(t,!a.syntax_retry && a.pending_catalog_root=="" && a.pending_index_edit.name=="")
        testing.expect(t,a.source_links.catalog==nil && a.source_memory.catalog==nil && a.source_memory.pending==0)
        testing.expect(t,a.cleanup_review.pending==nil && !a.cleanup_review.ready && a.cleanup_review.catalog==nil)
        await_reindexed_memory(t,a)
        testing.expect(t,same_path(a.catalog.root,second) && a.cleanup_review.catalog==a.catalog && len(a.cleanup_review.overview.allocations)==0)
        ensure_editor_tab(a); text_set(&a.query,"second-search")
        if !testing.expect(t,open_project_directory(a,first) && a.workspace_to_restore!=nil) { return }
        // Leave before the first project's saved tabs have been installed.
        if !testing.expect(t,open_project_directory(a,second)) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect_value(t,text_get(&a.query),"second-search")
        if !testing.expect(t,open_project_directory(a,first)) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect_value(t,text_get(&a.query),"first-search")
    }

    @test
    project_switch_restores_only_the_incoming_workspace :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        first,second:=e.join_path(home,"a"),e.join_path(home,"b")
        for root in ([]string{first,second}) {
            if !testing.expect(t,os.make_directory_all(root)==nil &&
                os.write_entire_file(e.join_path(root,"main.odin"),"package sample\nrun :: proc() { p:=new(int); free(p) }\n")==nil) { return }
        }
        a:=switch_test_open(t,home,first); defer switch_test_close(a)
        direct:=switch_test_open(t,home,second); defer switch_test_close(direct)
        thread.join(a.index_job.worker); service_index_job(a); ensure_editor_tab(a)
        a.memory_preload_disabled=true; a.memory_investigation_view=.VisualCode
        a.include_tests=true; a.include_dependencies=true; a.catalog_filters_open=true
        a.favorite_only=true; a.show_inactive=true; a.hidden_catalog_kinds={.Type}
        text_set(&a.query,"run"); text_set(&a.filter_package,"sample"); text_set(&a.filter_tag,"tag-a")
        a.left_width=380; a.right_width=333; a.bottom_height=149
        a.graph_sidebar_open=true; a.graph_sidebar_width=321
        a.memory_details_share[.Map]=0.65
        a.view_mode=.Source; a.preferred_view_mode=.Relationships
        a.definition_links_enabled=false; a.source_side_tab=.Inspector
        a.group_by_file=false; a.relation_depth=2; a.relationship_filters=e.Relationship_Filter{.Call}
        folder:=catalog_tree_path_key(.Directory,first)
        set_catalog_tree_expansion(&a.catalog_expanded,folder,true)
        set_catalog_tree_expansion(&a.catalog_filter_expanded,folder,false)
        catalog_tree_container(a).scroll={0,42}
        a.tabs.items[0].map_kind=.MemoryOverview
        await_reindexed_memory(t,a)
        a.cleanup_review.page=.Map; a.cleanup_review.show_limits=true
        text_set(&a.cleanup_review.filter,"only-a")
        a.memory_view.enabled=true; a.memory_view.lifetimes_selected=true; a.source_memory.catalog=a.catalog
        a.source_find.open=true; text_set(&a.source_find.query,"abc"); text_set(&a.path_search,"def")
        a.selected=7; a.selection[7]=true; a.call_query.origin.entry_key="previous"
        append(&a.navigation,Nav_Location{view_key="old-view"})
        a.mode_views[0].valid=true
        a.profile.navigation.site.entry=34; a.profile.selected=true
        a.canvas_middle_drag=true; a.drag_key="drag"; a.splitter_offset=50
        a.ui.focus_id=4; a.ui.active=5; a.ui.autoscroll.target=catalog_tree_container(a)
        ui.get_container(&a.ui,"Inspector").scroll={0,71}
        testing.expect(t,!open_project_directory(a,e.join_path(home,"missing")) && a.include_tests && a.cleanup_review.ready)
        if !testing.expect(t,open_project_directory(a,second),a.status) { return }
        // Compare before the incoming worker can publish or restore any tab.
        testing.expect(t,!a.include_tests && !a.include_dependencies && !a.catalog_filters_open)
        testing.expect(t,!a.favorite_only && !a.show_inactive && a.hidden_catalog_kinds=={})
        testing.expect(t,a.query.length==0 && a.filter_package.length==0 && a.filter_tag.length==0)
        testing.expect(t,a.left_width==direct.left_width && a.right_width==direct.right_width && a.bottom_height==direct.bottom_height)
        testing.expect(t,!a.graph_sidebar_open && a.graph_sidebar_width==direct.graph_sidebar_width)
        testing.expect(t,a.memory_details_share==direct.memory_details_share && a.cleanup_review.page==.Overview)
        testing.expect(t,!a.memory_view.enabled && !a.memory_view.lifetimes_selected && a.source_memory.catalog==nil)
        testing.expect(t,a.view_mode==direct.view_mode && a.preferred_view_mode==direct.preferred_view_mode)
        testing.expect(t,a.definition_links_enabled && a.group_by_file && a.relation_depth==1 && a.relationship_filters==nil && a.source_side_tab==.Outline)
        testing.expect(t,len(a.tabs.items)==0 && len(a.navigation)==0 && len(a.source_history.entries)==0 && a.selected==0 && len(a.selection)==0)
        testing.expect(t,!a.mode_views[0].valid && a.profile.navigation.site.entry==0 && !a.profile.selected)
        testing.expect(t,a.call_query.origin.entry_key=="" && !a.source_find.open && a.source_find.query.length==0 && a.path_search.length==0)
        testing.expect(t,!a.canvas_middle_drag && a.drag_key=="" && a.splitter_offset==0)
        testing.expect(t,len(a.catalog_expanded.states)==0 && len(a.catalog_filter_expanded.states)==0)
        testing.expect(t,a.ui.focus_id==0 && a.ui.active==0 && a.ui.autoscroll.target==nil && a.ui.text_width(0,"abc")==21)
        testing.expect(t,catalog_tree_container(a).scroll=={} && ui.get_container(&a.ui,"Inspector").scroll=={})
        testing.expect(t,a.memory_preload_disabled && a.memory_investigation_view==.VisualCode && a.settings_root==direct.settings_root)
        thread.join(a.index_job.worker); service_index_job(a); ensure_editor_tab(a)
        thread.join(direct.index_job.worker); service_index_job(direct)
        testing.expect(t,a.view_mode==direct.view_mode && a.view_key==direct.view_key && a.entry_key==direct.entry_key)
        text_set(&a.query,"only-b"); a.right_width=410; a.memory_details_share[.Overview]=0.55
        if !testing.expect(t,open_project_directory(a,first),a.status) { return }
        await_reindexed_memory(t,a)
        testing.expect(t,a.include_tests && a.include_dependencies && a.catalog_filters_open && a.favorite_only && a.show_inactive && .Type in a.hidden_catalog_kinds)
        testing.expect(t,text_get(&a.query)=="run" && text_get(&a.filter_package)=="sample" && text_get(&a.filter_tag)=="tag-a")
        testing.expect(t,a.left_width==380 && a.right_width==333 && a.bottom_height==149 && a.graph_sidebar_open && a.graph_sidebar_width==321)
        testing.expect(t,a.memory_details_share[.Map]==0.65 && a.memory_details_share[.Overview]==0)
        testing.expect(t,a.cleanup_review.page==.Map && a.cleanup_review.show_limits && text_get(&a.cleanup_review.filter)=="only-a")
        testing.expect(t,a.preferred_view_mode==.Relationships && !a.group_by_file && a.relation_depth==2 && a.relationship_filters==e.Relationship_Filter{.Call})
        testing.expect(t,!a.definition_links_enabled && a.source_side_tab==.Inspector)
        testing.expect(t,len(a.navigation)==1 && a.navigation[0].view_key=="old-view")
        testing.expect(t,a.catalog_expanded.states[folder] && folder in a.catalog_filter_expanded.states && !a.catalog_filter_expanded.states[folder])
        testing.expect(t,catalog_tree_container(a).scroll.y==42)
        if !testing.expect(t,open_project_directory(a,second),a.status) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,text_get(&a.query)=="only-b" && !a.include_tests && !a.include_dependencies && a.right_width==410)
        testing.expect(t,a.memory_details_share[.Overview]==0.55 && a.memory_details_share[.Map]==0 && a.cleanup_review.page==.Overview)
    }
}
