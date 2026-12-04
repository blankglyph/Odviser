package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    @test
    workspace_invalid_section_startup :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        dir:=e.metadata_dir(root)
        testing.expect(t,os.make_directory_all(dir)==nil)
        path:=e.join_path(dir,"exploration-workspace.json")
        doc:=`{"version":2,"tabs":[{"mode":"Source","map_kind":"MemoryOverview"}],"memory":{"page":"Overview","section":99}}`
        testing.expect(t,os.write_entire_file(path,doc)==nil)
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        if !testing.expect(t,cleanup_tab_active(a) && a.cleanup_review.overview_section==.Warnings &&
                           a.persistence.workspace_reset && strings.contains(persistence_notice(a),"workspace")) { return }
        testing.expect(t,report_test_text(t,path)==doc && !a.persistence.workspace_dirty)
        thread.join(a.index_job.worker); service_index_job(a)
        await_memory_review(a)
        path_test_click(t,a,path_test_overview,"Procedures (")
        testing.expect(t,a.cleanup_review.overview_section==.Procedures)
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=workspace_source_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,cleanup_tab_active(b) && !b.persistence.workspace_reset && b.cleanup_review.overview_section==.Procedures)
    }

    @test
    workspace_invalid_dormant_tabs :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        testing.expect(t,os.make_directory_all(e.metadata_dir(root))==nil)
        path:=e.join_path(e.metadata_dir(root),"exploration-workspace.json")
        doc:=`{"version":2,"active_tab":-9,"tag_filter":"keep","tabs":[
            {"mode":2,"source_file":"./main.odin","source_whole_file":true,"source_pane":2},
            {"mode":-1},{"preferred_mode":9},{"map_kind":"Close"},{"source_side":99},{"source_pane":3},
            {"selection":{"kind":100}},{"selection":{"container_kind":-5}},{"outline_symbol_kind":88},
            {"source_line":9223372036854775807},{"source_location":{"offset":-1}},
            {"source_pane":-1},{"relation_depth":99},{"source_scroll":[-1,0]},
            {"graph":{"kind":9}},{"mode":"Source","graph":{"kind":"Relations"}},
            {"navigation":[{"relation_kind":99}]},{"navigation":[{"call_query":{"mode":-1}}]},
            {"navigation":[{"options":{"depth":-1}}]},
            {"navigation":[{"kind":"Body","recursive_nodes":[{"position":[0,1e30]}]}]},
            {"mode_views":[{"valid":true,"location":{"kind":"Overview"}}]},
            {"mode_views":[{},{"navigation":[{"call_query":{"target":{"kind":-4}}}]}]},
            {"mode_views":[{},{},{"source_identity":{"text_len":-1}}]},
            {"graph":{"zoom":-1}},{"graph":{"zoom":1e30}},{"graph":{"pan":[1e25,0]}},
            {"mode":"Source","navigation":[{"catalog_selected_index":9223372036854775807}]}
        ]}`
        testing.expect(t,os.write_entire_file(path,doc)==nil)
        decoded:=new(Workspace_State)
        err:=json.unmarshal(transmute([]u8)doc,decoded,spec=.JSON,flags={.Disallow_Integer_Wrap})
        if !testing.expectf(t,err==nil,"decode: %v",err) { return }
        a:=workspace_source_open(t,home,root); defer switch_test_close(a)
        testing.expect_value(t,len(a.tabs.items),27)
        if !testing.expect(t,a.persistence.workspace_reset && len(a.tabs.items)==27 && a.tabs.active==0 &&
                           a.source_tab==2 && strings.contains(a.source_text,"helper") && text_get(&a.filter_tag)=="keep") { return }
        for i in 1..<len(a.tabs.items)-1 {
            switch_editor_tab(a,i)
            testing.expectf(t,a.view_mode==.Source && a.preferred_view_mode==.Source && a.source_tab==0 &&
                            len(a.navigation)==0 && !a.mode_views[0].valid,"invalid tab %d",i)
        }
        switch_editor_tab(a,len(a.tabs.items)-1)
        if !testing.expect(t,len(a.navigation)==1) { return }
        testing.expect(t,a.navigation[0].catalog_selected_index== -1 && a.navigation[0].zoom==1)
        switch_editor_tab(a,0)
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=workspace_source_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,!b.persistence.workspace_reset && b.source_tab==2 && text_get(&b.filter_tag)=="keep")
    }

    @test
    workspace_invalid_preferences_and_revisions :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        first:=workspace_source_open(t,home,root)
        e.annotation(&first.project,"run").notes="preserve me"; first.dirty=true
        testing.expect_value(t,save_editor(first,include_workspace=false),"")
        path:=editor_workspace_path(first)
        switch_test_close(first)
        project:=e.join_path(e.metadata_dir(root),"project.json")
        before:=report_test_text(t,project)
        doc:=`{"version":2,"active_tab":2147483647,"tabs":[{"mode":"Source"}],"left_width":1e30,
            "right_width":300,"bottom_height":150,"graph_sidebar_width":-10,"memory_details":{"Map":5},
            "explorer_scroll":[0,2147483647],"favorites":true,
            "memory":{"page":-2,"handoff_stage":9,"section":5,"lists":{
            "Warnings":{"level":"Information"},"Allocators":{"group":"Kind"},"Owners":{"group":99},
            "Notes":{"group":"Kind","search":"keep"},"Borrows":{"group":"Package"},"Types":{"trace":-1}}}}`
        testing.expect(t,os.write_entire_file(path,doc)==nil)
        a:=workspace_source_open(t,home,root); defer switch_test_close(a)
        v:=&a.cleanup_review
        testing.expect(t,a.persistence.workspace_reset && a.tabs.active==0 && a.favorite_only && a.left_width<65536 &&
                       a.graph_sidebar_width>=0 && a.memory_details_share[.Map]==0 && v.page==.Overview &&
                       v.handoff_stage==.Prepare && v.overview_section==.Borrows)
        for &list,section in v.lists {
            if section==.Notes { testing.expect(t,list.filter.group==.Kind && list.filter.length==4); continue }
            testing.expect(t,list.filter.group==.List && list.filter.level==.All && list.filter.trace==.All)
        }
        other:=`{"version":2,"tabs":[{"mode":"Source"}],"search":"another window"}`
        testing.expect(t,os.write_entire_file(path,other)==nil)
        a.persistence.workspace_dirty=true
        testing.expect(t,strings.contains(save_editor_workspace(a),"changed") && a.persistence.workspace_dirty)
        testing.expect(t,report_test_text(t,path)==other && report_test_text(t,project)==before)
    }

    @test
    workspace_rejects_unsafe_documents :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=workspace_source_open(t,home,root); defer switch_test_close(a)
        path:=editor_workspace_path(a)
        for doc in ([]string{"",`{"version":2,"tabs":[`,`{"version":2,"tabs":[{}]}!`,`{"version":2,"tabs":[]}`,
            `{"version":3,"tabs":[{}]}`,`{"version":2,"tabs":[{"mode":"Unknown"}]}`,
            `{"version":2,"tabs":[{"mode":1.5}]}`,`{"version":2,"tabs":[{"source_pane":18446744073709551616}]}`,
            `{"version":2,"tabs":[{"source_scroll":[0,4294967296]}]}`,
            `{"version":2,"tabs":[{"relationship_filters":32}]}`,
            `{"version":2,"tabs":[{"navigation":[{"options":{"relationship_filters":64}}]}]}`,
            `{"version":2,"tabs":[{"mode_views":[{},{},{},{}]}]}`,
            e.cat(`{"version":2,"tabs":[`,strings.repeat("{},",WORKSPACE_MAX_TABS),`{}]}`)}) {
            testing.expect(t,os.write_entire_file(path,doc)==nil)
            load_editor_workspace(a)
            testing.expectf(t,a.workspace_to_restore==nil && a.persistence.workspace_reset && !a.persistence.workspace_unreadable,
                            "Expected workspace reset for %s",doc[:min(len(doc),80)])
        }
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=workspace_source_open(t,home,root); defer switch_test_close(b)
        testing.expect(t,!b.persistence.workspace_reset && len(b.tabs.items)>0)
    }
}
