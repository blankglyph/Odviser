package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    check_relationship_workspace :: proc(t:^testing.T,a:^Editor,focus:string,filters:e.Relationship_Filter,grouped:bool,depth:int) {
        data:=report_test_text(t,editor_workspace_path(a))
        state:Workspace_State
        if !testing.expect(t,json.unmarshal(transmute([]u8)data,&state,spec=.JSON)==nil && len(state.tabs)>state.active_tab) { return }
        tab:=&state.tabs[state.active_tab]
        graph,ok:=tab.graph.?
        testing.expect(t,ok && tab.mode==.Relationships && graph.relation_focus==focus &&
                       tab.relationship_filters==filters && tab.group_by_file==grouped && tab.relation_depth==depth)
    }

    @test
    refresh_relationship_saved_focus :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for grouped in ([]bool{false,true}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            open_preference_map(t,a)
            set_relationship_file_grouping(a,grouped)
            set_relationship_filters(a,{.Call,.Type})
            if !testing.expect(t,len(a.view.nodes)>=2 && len(a.view.links)>0) { return }
            key:=strings.clone(projected_layout_key(a))
            a.view.pan={49,63}; a.view.zoom=.7
            node:=&a.view.nodes[0]; node.position={812,718}; node.collapsed=true; a.dirty=true
            want:=e.Node_Layout{node.id,node.position,true,node.stores_expanded}
            save_workspace(a); await_catalog_export(t,a)
            testing.expect(t,!a.persistence.workspace_dirty && !a.dirty)
            path:=editor_workspace_path(a)
            before:=report_test_text(t,path)
            main_menu_run(a,.Refresh)
            thread.join(a.index_job.worker); await_reindexed_memory(t,a)
            testing.expect(t,!a.persistence.workspace_dirty && report_test_text(t,path)==before)
            testing.expect_value(t,save_editor_on_leave(a),"")
            check_relationship_workspace(t,a,".::run",{.Call,.Type},grouped,1)
            expect_saved_node(t,root,key,want)
            b:=layout_test_open(t,home,root); defer switch_test_close(b)
            for editor in ([]^Editor{a,b}) {
                if !testing.expect(t,relation_view(editor) && editor.relation_overview && strings.has_suffix(editor.relation_focus,"::run") &&
                    active_relationship_filters(editor)=={.Call,.Type} && editor.view_key==relationship_view_key(editor) &&
                    projected_layout_key(editor)==key && len(editor.view.links)>0 && len(editor.view.nodes)>=2) { return }
                testing.expect(t,editor.view.pan=={49,63} && editor.view.zoom==.7 && editor.relationship_files.active==grouped &&
                    editor.view.nodes[0].name=="run" && editor.view.nodes[0].position==want.position && editor.view.nodes[0].collapsed)
            }
        }
    }

    @test
    refresh_relationship_pending_controls :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=preference_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a)
        refresh_index(a); thread.join(a.index_job.worker)
        testing.expect(t,a.catalog==nil && !a.persistence.workspace_dirty)
        set_relationship_filters(a,{.Call,.Data})
        set_relationship_file_grouping(a,false)
        testing.expect(t,a.persistence.workspace_dirty && !a.group_by_file && active_relationship_filters(a)=={.Call,.Data})
        a.relation_depth=2; a.include_tests=true; a.include_dependencies=true; a.show_inactive=true
        catalog_visibility_changed(a)
        refresh_index(a)
        testing.expect_value(t,save_editor_workspace(a),"")
        check_relationship_workspace(t,a,".::run",{.Call,.Data},false,2)
        thread.join(a.index_job.worker); service_index_job(a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            expect_preference_map(t,editor)
            testing.expect(t,active_relationship_filters(editor)=={.Call,.Data} && !editor.group_by_file &&
                editor.relation_depth==2 && !editor.persistence.workspace_dirty && !editor.relationship_files.active)
        }
    }

    @test
    refresh_relationship_missing_focus :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for replacement in ([]string{"","renamed :: proc() {}","run :: proc() {}\nrun :: proc() {}"}) {
            home:=test_project_path(t); root:=persistence_fixture(t,home)
            a:=layout_test_open(t,home,root); defer switch_test_close(a)
            open_preference_map(t,a)
            set_relationship_filters(a,{.Call,.Type})
            testing.expect_value(t,save_editor_workspace(a),"")
            testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),e.cat("package sample\nkeep :: proc() {}\n",replacement))==nil)
            refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
            testing.expect_value(t,save_editor_on_leave(a),"")
            check_relationship_workspace(t,a,"",{.Call,.Type},true,1)
            b:=layout_test_open(t,home,root); defer switch_test_close(b)
            for editor in ([]^Editor{a,b}) {
                testing.expect(t,relation_view(editor) && editor.relation_focus=="" && editor.selected==0 &&
                    selected_catalog_entry(editor)==nil && active_relationship_filters(editor)=={.Call,.Type} &&
                    editor.view_key==relationship_view_key(editor) && len(editor.view.nodes)>0 && !editor.persistence.workspace_dirty)
            }
        }
    }

    @test
    refresh_relationship_reordered_neighbors :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a); set_relationship_filters(a,{.Call})
        helper:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::helper"))
        select_relationship_focus(a,helper)
        node:=e.node_by_id(&a.view,a.selected)
        if !testing.expect(t,node!=nil && node.name=="helper") { return }
        node.position={721,632}; node.collapsed=true; a.dirty=true
        testing.expect_value(t,save_editor(a),"")
        file:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(file,"package sample\nadded :: proc() {}\nhelper :: proc() {}\nrun :: proc() { added(); helper() }\n")==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        testing.expect_value(t,save_editor_on_leave(a),"")
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            testing.expect(t,strings.has_suffix(editor.relation_focus,"::run") && len(editor.view.links)==2)
            selected:=e.node_by_id(&editor.view,editor.selected)
            testing.expect(t,selected!=nil && selected.name=="helper" && selected.position=={721,632} && selected.collapsed)
            for n in editor.view.nodes { if n.name=="added" { testing.expect(t,!n.collapsed && n.position!={721,632}) } }
        }
    }

    @test
    refresh_relationship_mode_during_index :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a); set_relationship_filters(a,{.Call,.Type})
        a.view.pan={62,73}
        switch_view_mode(a,.Source)
        refresh_index(a); thread.join(a.index_job.worker)
        switch_view_mode(a,.Relationships)
        testing.expect_value(t,save_editor_workspace(a),"")
        service_index_job(a)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            testing.expect(t,relation_view(editor) && strings.has_suffix(editor.relation_focus,"::run") &&
                active_relationship_filters(editor)=={.Call,.Type} && editor.view.pan=={62,73})
        }
    }

    @test
    refresh_relationship_parked_maps_and_switch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        other:=e.join_path(home,"other")
        testing.expect(t,os.make_directory_all(other)==nil)
        library:=e.join_path(root,"library")
        testing.expect(t,os.make_directory_all(library)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(library,"lib.odin"),"package library\n") == nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"type.odin"),"package sample\nimport \"library\"\nPoint :: struct { x:int }\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a); set_relationship_filters(a,{.Type,.Call})
        a.view.pan={11,22}
        switch_view_mode(a,.VisualCode); switch_view_mode(a,.Relationships)
        switch_view_mode(a,.Source)
        new_editor_tab(a)
        point:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::Point"))
        pkg:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::package"))
        if !testing.expect(t,point!=nil && pkg!=nil) { return }
        a.view_mode=.Relationships; open_declaration_relationships(a,point)
        set_relationship_filters(a,{})
        set_relationship_file_grouping(a,false)
        new_editor_tab(a)
        a.view_mode=.Relationships; open_declaration_relationships(a,pkg)
        // Older tabs could save declaration categories on a package view.
        a.relationship_filters=e.Relationship_Filter{.Import,.Data}
        reload_relationship_view(a)
        project_map_tab(a,.Packages)
        for &relation in a.catalog.relations { if relation.kind==.Import { relation.unresolved=true } }
        package_view_key:=a.view_key
        // A saved package tab can have Imports turned off from the old checkbox.
        a.relationship_filters=e.Relationship_Filter{}
        reload_relationship_view(a)
        if !testing.expect(t,active_relationship_filters(a)=={.Import} && a.relation_focus=="" && len(a.view.links)==1 && a.view_key==package_view_key) { return }
        link:=a.view.links[0]
        socket:=e.socket_by_id(e.node_by_id(&a.view,link.from_node),link.from_socket,true)
        testing.expect(t,socket!=nil && socket.name=="imports" && link.broken)
        file:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(file,"package sample\n// shifted\nhelper :: proc() {}\nrun :: proc() { helper() }\n")==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        if !testing.expect(t,open_project_directory(a,other)) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,relation_view(a) && active_relationship_filters(a)=={.Import} && a.relation_focus=="" &&
            a.relation_depth==1 && a.group_by_file && !a.persistence.workspace_dirty)
        if !testing.expect(t,open_project_directory(a,root)) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        if !testing.expect(t,len(a.tabs.items)==4 && a.tabs.active==3 && !a.persistence.workspace_reset) { return }
        testing.expect(t,relation_view(a) && active_relationship_filters(a)=={.Import} && a.relation_focus=="" && len(a.view.links)==1)
        switch_editor_tab(a,2)
        testing.expect(t,strings.has_suffix(a.relation_focus,"::package") && active_relationship_filters(a)=={.Import} &&
            !a.relation_overview && a.view_key==relationship_view_key(a))
        switch_editor_tab(a,1)
        testing.expect(t,strings.has_suffix(a.relation_focus,"::Point") && active_relationship_filters(a)=={} &&
            a.relation_overview && !a.group_by_file && len(a.view.nodes)==1 && len(a.view.links)==0)
        switch_editor_tab(a,0)
        testing.expect(t,a.view_mode==.Source)
        switch_view_mode(a,.Relationships)
        testing.expect(t,relation_view(a) && strings.has_suffix(a.relation_focus,"::run") && a.view.pan=={11,22} &&
            active_relationship_filters(a)=={.Type,.Call} && a.group_by_file && !a.persistence.workspace_dirty)
    }

    @test
    refresh_relationship_session_only :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        if !fixture_writable(t,root,false) { return }
        defer fixture_writable(t,root,true)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a); set_relationship_filters(a,{.Call,.Uncertain})
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        testing.expect(t,a.persistence.session_only && a.persistence.workspace_dirty &&
            active_relationship_filters(a)=={.Call,.Uncertain} && strings.has_suffix(a.relation_focus,"::run") &&
            !os.exists(e.metadata_dir(root)))
        testing.expect(t,save_editor_workspace(a)!="" && a.persistence.workspace_dirty)
        if !fixture_writable(t,root,true) { return }
        testing.expect_value(t,save_editor_workspace(a),"")
        check_relationship_workspace(t,a,".::run",{.Call,.Uncertain},true,1)
    }

    @test
    refresh_relationship_call_path :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        open_preference_map(t,a); set_relationship_filters(a,{.Call,.Data})
        a.view.pan={67,90}
        start_call_query(a,relationship_workspace_entry(a))
        query:=a.call_query; query.mode=.Between
        query.target=own_view_selection(a,declaration_view_selection(e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::helper"))))
        if !testing.expect(t,open_call_query(a,query) && a.call_map.found) { return }
        file:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(file,"package sample\n// moved\nhelper :: proc() {}\nrun :: proc() { helper() }\n")==nil)
        refresh_index(a); thread.join(a.index_job.worker); service_index_job(a)
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            if !testing.expect(t,call_path_active(editor) && editor.call_map.found && len(editor.view.links)==1 &&
                view_selection_entry(editor,editor.call_query.origin)!=nil && view_selection_entry(editor,editor.call_query.target)!=nil) { return }
            return_from_call_path(editor)
            testing.expect(t,editor.relation_overview && strings.has_suffix(editor.relation_focus,"::run") &&
                editor.view.pan=={67,90} && active_relationship_filters(editor)=={.Call,.Data})
        }
    }
}
