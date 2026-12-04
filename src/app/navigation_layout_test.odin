package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    layout_test_open :: proc(t:^testing.T,home,root:string) -> ^Editor {
        a:=switch_test_open(t,home,root)
        a.canvas={0,0,800,600}
        thread.join(a.index_job.worker)
        service_index_job(a)
        ensure_editor_tab(a)
        return a
    }

    expect_saved_node :: proc(t:^testing.T,root,key:string,want:e.Node_Layout) {
        project,err:=load_exploration_workspace(root)
        testing.expect_value(t,err,"")
        for layout in project.layouts {
            if layout.key!=key { continue }
            for item in layout.nodes {
                if item.id==want.id { testing.expect_value(t,item,want); return }
            }
        }
        testing.expect(t,false,"Missing persisted node layout")
    }

    @test
    dormant_modes_use_latest_project_layout :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for mode in ([]View_Mode{.Relationships,.VisualCode}) {
            for grouped in ([]bool{false,true}) {
                if mode==.VisualCode && grouped { continue }
                home:=test_project_path(t); root:=persistence_fixture(t,home)
                a:=layout_test_open(t,home,root); defer switch_test_close(a)
                run:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
                if !testing.expect(t,run!=nil) { return }
                open :: proc(a:^Editor,mode:View_Mode,run:^e.Catalog_Entry,grouped:bool) {
                    a.group_by_file=grouped
                    a.preferred_view_mode=mode
                    if !apply_declaration_selection_mode(a,run) { open_declaration_relationships(a,run) }
                }
                open(a,mode,run,grouped)
                if !testing.expect(t,a.view_mode==mode && len(a.view.nodes)>0) { return }
                key:=strings.clone(projected_layout_key(a))
                id:=a.view.nodes[0].id
                camera:=e.Vec2{44,88}
                a.view.pan=camera; a.view.zoom=.75
                switch_view_mode(a,.Source)
                new_editor_tab(a)
                open(a,mode,run,grouped)
                if !testing.expect(t,projected_layout_key(a)==key) { return }
                node:=e.node_by_id(&a.view,id)
                if !testing.expect(t,node!=nil) { return }
                node.position={912,801}; node.collapsed=true; node.stores_expanded=true
                want:=e.Node_Layout{id,node.position,true,true}
                a.view.pan={11,22}; a.view.zoom=1.25; a.dirty=true
                save_workspace(a); await_catalog_export(t,a)
                testing.expect(t,!a.dirty)
                expect_saved_node(t,root,key,want)
                switch_editor_tab(a,0)
                testing.expect(t,a.view_mode==.Source)
                testing.expect_value(t,save_editor_workspace(a),"")
                b:=layout_test_open(t,home,root); defer switch_test_close(b)
                for editor in ([]^Editor{a,b}) {
                    testing.expect(t,editor.view_mode==.Source)
                    switch_view_mode(editor,mode)
                    if !testing.expect(t,editor.view_mode==mode && projected_layout_key(editor)==key) { return }
                    restored:=e.node_by_id(&editor.view,id)
                    if !testing.expect(t,restored!=nil) { return }
                    testing.expect_value(t,restored.position,want.position)
                    testing.expect(t,restored.collapsed && restored.stores_expanded)
                    testing.expect(t,editor.view.pan==camera && editor.view.zoom==.75 && !editor.dirty)
                }
                testing.expect_value(t,save_editor_on_leave(a),"")
                expect_saved_node(t,root,key,want)
                project,err:=load_exploration_workspace(root)
                testing.expect_value(t,err,"")
                shared:e.Graph
                testing.expect(t,e.apply_layout(&project,key,&shared) && shared.pan=={11,22} && shared.zoom==1.25)
                switch_editor_tab(a,1)
                testing.expect(t,a.view.pan=={11,22} && a.view.zoom==1.25)
                testing.expect_value(t,e.node_by_id(&a.view,id).position,want.position)
                a.view.pan={63,64}; a.dirty=true
                testing.expect_value(t,save_editor(a),"")
                project,err=load_exploration_workspace(root)
                testing.expect_value(t,err,"")
                testing.expect(t,e.apply_layout(&project,key,&shared) && shared.pan=={63,64})
            }
        }
    }

    @test
    call_path_back_preserves_both_relationship_layouts :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        run:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        if !testing.expect(t,run!=nil) { return }
        a.view_mode=.Relationships; a.group_by_file=false
        open_relations(a,.Call,run.key)
        if !testing.expect(t,len(a.view.nodes)>0) { return }
        plain:=strings.clone(projected_layout_key(a))
        id:=a.view.nodes[0].id
        a.view.nodes[0].position={22,23}
        set_relationship_file_grouping(a,true)
        grouped:=strings.clone(projected_layout_key(a))
        if !testing.expect(t,grouped!=plain) { return }
        a.view.pan={33,34}
        start_call_query(a,run)
        if !testing.expect(t,call_path_active(a) && len(a.navigation)==1) { return }
        new_editor_tab(a); a.view_mode=.Relationships
        open_relations(a,.Call,run.key)
        if !testing.expect(t,projected_layout_key(a)==grouped && len(a.view.nodes)>0) { return }
        a.view.nodes[0].position={188,55}; a.view.nodes[0].collapsed=true; a.dirty=true
        testing.expect_value(t,save_editor(a),"")
        switch_editor_tab(a,0); return_from_call_path(a)
        testing.expect(t,projected_layout_key(a)==grouped && a.view.pan=={33,34})
        testing.expect(t,a.view.nodes[0].position=={188,55} && a.view.nodes[0].collapsed)
        set_relationship_file_grouping(a,false)
        testing.expect(t,a.view.nodes[0].position=={22,23} && !a.view.nodes[0].collapsed)
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_saved_node(t,root,plain,{id,{22,23},false,false})
        expect_saved_node(t,root,grouped,{id,{188,55},true,false})
    }

    @test
    caller_history_uses_edits_from_other_tabs :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        run:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        helper:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::helper"))
        if !testing.expect(t,run!=nil && helper!=nil && e.ensure_entry_syntax(a.catalog,helper)) { return }
        open_visual_code_declaration(a,run)
        if !testing.expect(t,len(a.view.nodes)>0 && len(a.navigation)==1) { return }
        key:=strings.clone(projected_layout_key(a))
        id:=a.view.nodes[0].id
        a.selected=id; a.selection[id]=true; a.view.pan={14,25}
        enter_source_procedure(a,&a.view,helper)
        if !testing.expect(t,len(a.navigation)==2 && len(a.navigation[1].recursive_nodes)==0) { return }
        other_key:=strings.clone(projected_layout_key(a))
        a.view.nodes[0].position={53,47}; a.dirty=true
        other:=e.Node_Layout{a.view.nodes[0].id,{53,47},false,false}
        new_editor_tab(a)
        a.preferred_view_mode=.VisualCode
        _=apply_declaration_selection_mode(a,run)
        if !testing.expect(t,key==projected_layout_key(a)) { return }
        a.view.nodes[0].position={111,222}; a.view.nodes[0].collapsed=true; a.dirty=true
        want:=e.Node_Layout{id,{111,222},true,false}
        testing.expect_value(t,save_editor(a),"")
        switch_editor_tab(a,0); go_parent(a)
        testing.expect(t,projected_layout_key(a)==key && a.selected==id && a.selection[id] && a.view.pan=={14,25})
        testing.expect(t,a.view.nodes[0].position==want.position && a.view.nodes[0].collapsed)
        other_root:=e.join_path(home,"other")
        testing.expect(t,os.make_directory_all(other_root)==nil)
        if !testing.expect(t,open_project_directory(a,other_root)) { return }
        expect_saved_node(t,root,key,want)
        expect_saved_node(t,root,other_key,other)
        if !testing.expect(t,open_project_directory(a,root)) { return }
        thread.join(a.index_job.worker); service_index_job(a)
        if !testing.expect(t,projected_layout_key(a)==key && len(a.view.nodes)>0) { return }
        testing.expect_value(t,a.view.nodes[0].position,want.position)
        go_parent(a)
        testing.expect(t,procedure_root_view(a) && len(a.navigation)==0)
    }

    @test
    recursive_caller_arrangement_is_private :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package sample\nrun :: proc() { run() }\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        run:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::run"))
        if !testing.expect(t,run!=nil) { return }
        open_visual_code_declaration(a,run)
        if !testing.expect(t,len(a.view.nodes)>0 && len(a.navigation)==1) { return }
        key:=strings.clone(projected_layout_key(a))
        id:=a.view.nodes[0].id
        a.view.nodes[0].position={11,12}; a.view.pan={31,32}; a.view.zoom=.7
        a.selected=id; a.selection[id]=true
        enter_source_procedure(a,&a.view,run)
        if !testing.expect(t,len(a.navigation)==2 && len(a.navigation[1].recursive_nodes)>0) { return }
        a.view.nodes[0].position={100,200}; a.view.nodes[0].collapsed=true; a.dirty=true
        want:=e.Node_Layout{id,{100,200},true,false}
        testing.expect_value(t,save_editor(a),"")
        expect_saved_node(t,root,key,want)
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        for editor in ([]^Editor{a,b}) {
            if !testing.expect(t,len(editor.navigation)==2) { return }
            go_parent(editor)
            if !testing.expect(t,len(editor.view.nodes)>0 && projected_layout_key(editor)==key) { return }
            testing.expect(t,editor.view.nodes[0].position=={11,12} && !editor.view.nodes[0].collapsed)
            testing.expect(t,editor.selected==id && editor.view.pan=={31,32} && editor.view.zoom==.7)
        }
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_saved_node(t,root,key,want)
        // Editing just one field in the caller must preserve the callee's other changes.
        a.view.nodes[0].stores_expanded=true; a.dirty=true; want.stores_expanded=true
        testing.expect_value(t,save_editor(a),"")
        expect_saved_node(t,root,key,want)
        a.view.nodes[0].position={77,88}; a.dirty=true; want.position={77,88}
        go_parent(a)
        testing.expect(t,procedure_root_view(a))
        testing.expect_value(t,save_editor_on_leave(a),"")
        expect_saved_node(t,root,key,want)
    }
}
