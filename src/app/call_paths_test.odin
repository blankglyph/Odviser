package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

@test
call_path_picker_arrows_and_source_tab :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=new(Editor)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    defer clear_editor_tabs(a); defer release_source_state(a); defer destroy_source_outline(&a.source_outline)
    a.selection=make(map[e.Id]bool); a.canvas={0,0,1400,700}; a.graph_workspace=a.canvas
    a.project=e.new_project(); a.root=e.absolute_path("tests/fixtures/call_paths")
    catalog:=e.build_catalog(a.root,&a.project.config); a.catalog=&catalog
    origin:=e.catalog_entry(&catalog,e.cat(catalog.root,"::main"))
    a.explore_only=true
    catalog_tree_select(a,{kind=.Declaration,entry_index=catalog_entry_index(a,origin)})

    // Drive the rendered controls, including the exact row for the left package.
    frame :: proc(a:^Editor,inspector:bool) {
        ui.begin(&a.ui)
        if a.popup==.PathTarget { popup_ui(a,1200,720) }
        else if !inspector { graph_header(a) }
        else if ui.begin_window(&a.ui,"Controls",{0,0,700,440},{.NO_TITLE}) {
            inspector_contents(a,1200,720)
            ui.end_window(&a.ui)
        }
        ui.end(&a.ui)
    }
    click_label :: proc(t:^testing.T,a:^Editor,prefix:string,inspector:=false) -> bool {
        frame(a,inspector)
        for command in a.ui.commands {
            label,ok:=command.variant.(ui.Command_Text)
            if !ok || !strings.has_prefix(label.str,prefix) { continue }
            x,y:=label.pos.x+3,label.pos.y+5
            ui.input_mouse_move(&a.ui,x,y); frame(a,inspector)
            ui.input_mouse_down(&a.ui,x,y,.LEFT); ui.input_mouse_up(&a.ui,x,y,.LEFT); frame(a,inspector)
            return true
        }
        testing.expectf(t,false,"Expected a visible %s control",prefix); return false
    }
    switch_view_mode(a,.Relationships)
    frame(a,false)
    colors:=RELATIONSHIP_COLORS
    declaration_filters:=e.Relationship_Filter{.Call,.Type,.Data,.Uncertain}
    for label,category in RELATIONSHIP_FILTER_LABELS {
        matched:=false
        for command in a.ui.commands {
            text,ok:=command.variant.(ui.Command_Text)
            if !ok || text.str!=label { continue }
            matched=true
            testing.expectf(t,text.color==transmute(ui.Color)colors[category],"%s filter label matches its wire color",label)
            break
        }
        testing.expectf(t,matched==(category in declaration_filters),"%s filter visibility matches declaration scope",label)
    }
    if !click_label(t,a,"All") || !testing.expect(t,active_relationship_filters(a)=={} && len(a.view.links)==0) { return }
    if !click_label(t,a,"Calls") || !testing.expect(t,active_relationship_filters(a)=={.Call}) { return }
    if !click_label(t,a,"All") || !testing.expect(t,active_relationship_filters(a)==declaration_filters) { return }
    if !click_label(t,a,"Data") { return }
    filters:=declaration_filters-{.Data}
    if !testing.expect(t,active_relationship_filters(a)==filters) { return }
    view_key:=a.view_key
    a.view.pan={137,-91}; a.view.zoom=.79
    if !click_label(t,a,"Call paths") || !testing.expect(t,call_path_active(a) && a.view.nodes[0].name=="main") { return }
    if !click_label(t,a,"Find path to") || !testing.expect_value(t,a.popup,Popup.PathTarget) { return }
    if !click_label(t,a,"left.finish") || !testing.expect(t,a.call_map.found && a.call_map.hops==3) { return }
    // Both the drawn shaft and the arrowhead accept the native canvas click.
    saved:=gfx.state; defer { gfx.state=saved }
    g:=current_graph(a)
    chosen:e.Source_Location
    for link in g.links {
        shape:=relationship_arrow_shape(a,g,e.node_by_id(g,link.from_node),e.node_by_id(g,link.to_node),link)
        for point in ([2]gfx.Vector2{gfx.cubic_point(shape.start,shape.control1,shape.control2,shape.base,0.5),shape.tip}) {
            gfx.state.mouse=point; gfx.state.presses={.LEFT}
            canvas_input(a)
            if !testing.expect_value(t,a.call_site,link.id) { return }
            site,caller:=selected_call_site(a)
            preview:=selected_source_content(a)
            testing.expect(t,preview.first_offset==site.source.offset && preview.text==caller.file.src[site.source.offset:site.source.end_offset])
            if preview.text=="step()" && site.source.column>chosen.column { chosen=site.source }
        }
    }
    if !testing.expect(t,chosen.column>1) { return }
    for link in g.links {
        if catalog.relations[a.call_map.sites[link.id].relation].source==chosen { select_call_site(a,link.id); break }
    }
    gfx.state.presses={}
    if !click_label(t,a,"Group by file") || !testing.expect(t,a.relationship_files.active && len(a.relationship_files.frames)>1) { return }
    if !click_label(t,a,"Open in Source tab",true) { return }
    service_editor_tab_request(a)
    testing.expect(t,a.view_mode==.Source && a.source_view_content.whole_file && a.source_location==chosen && a.source_view_reveal_offset==chosen.offset+1)
    close_editor_tab(a,1)
    site,_:=selected_call_site(a)
    testing.expect(t,call_path_active(a) && a.relationship_files.active && site!=nil && site.source==chosen)
    step:=e.catalog_entry(&catalog,e.cat(catalog.root,"::step"))
    catalog_tree_select(a,{kind=.Declaration,entry_index=catalog_entry_index(a,step)})
    testing.expect(t,call_path_active(a) && a.call_query.origin.entry_key==step.key && a.call_site==0)
    if !click_label(t,a,"Callers of") || !testing.expect(t,a.call_query.mode==.Incoming && len(a.view.links)==3) { return }
    if !click_label(t,a,"Back") { return }
    testing.expect(t,!call_path_active(a) && a.relation_overview && a.relation_focus==origin.key && a.view_key==view_key)
    testing.expect(t,active_relationship_filters(a)==filters && a.view.pan=={137,-91} && a.view.zoom==.79)
}
