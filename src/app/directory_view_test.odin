package main

import "core:mem"
import "core:testing"
import e "../engine"
import ui "../ui"

@test
directory_view_opens_children_and_keeps_source_history :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_type_identity",ready=false)
    a.tabs.items[0].map_kind=.None
    a.view_mode=.Source; a.preferred_view_mode=.VisualCode
    a.graph_workspace={0,200,760,420}
    mem.dynamic_arena_init(&a.session_arena)
    defer {
        path_test_close(a)
        release_source_state(a); delete(a.source_history.entries)
        destroy_source_outline(&a.source_outline)
        destroy_catalog_tree_cache(&a.catalog_tree_cache)
        clear_catalog_tree_expansion(&a.catalog_expanded)
        mem.dynamic_arena_destroy(&a.session_arena)
    }
    draw :: proc(a:^Editor) {
        graph_header(a)
        source_view_ui(a)
    }
    frame :: proc(a:^Editor) {
        ui.begin(&a.ui); draw(a); ui.end(&a.ui)
    }
    click :: proc(t:^testing.T,a:^Editor,label:string) {
        testing.expectf(t,memory_overview_click_text(a,draw,label,true),"Missing directory control %s",label)
        frame(a)
    }
    set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.Directory,a.root),false)
    rows:=cached_catalog_tree(a,&a.catalog_expanded,false)
    if !testing.expect(t,len(rows)==1) { return }
    catalog_tree_select(a,rows[0])
    frame(a)
    testing.expect(t,source_link_smoke_text(a,"api") && source_link_smoke_text(a,"sample.odin"))
    testing.expect(t,!source_link_smoke_text(a,"types.odin") && !source_link_smoke_text(a,"Visual Code"))
    click(t,a,"api")
    api:=e.join_path(a.root,"api")
    testing.expect(t,same_path(a.source_view_selection.path,api) && a.catalog_reveal_workspace)
    testing.expect(t,source_link_smoke_text(a,"types.odin") && !source_link_smoke_text(a,"sample.odin"))
    click(t,a,"Up")
    testing.expect(t,same_path(a.source_view_selection.path,a.root))
    click(t,a,"Back")
    testing.expect(t,same_path(a.source_view_selection.path,api))
    click(t,a,"types.odin")
    testing.expect(t,a.source_view_content.whole_file && same_path(a.source_view_content.file,e.join_path(api,"types.odin")))
    testing.expect(t,source_link_smoke_text(a,"Visual Code") && a.preferred_view_mode==.VisualCode)
    click(t,a,"Back")
    testing.expect(t,directory_view_active(a) && same_path(a.source_view_selection.path,api))
    click(t,a,"Forward")
    testing.expect(t,a.source_view_content.whole_file)
    click(t,a,"Back")
    ui.input_key_down(&a.ui,.CTRL)
    click(t,a,"types.odin")
    ui.input_key_up(&a.ui,.CTRL)
    service_editor_tab_request(a)
    testing.expect(t,len(a.tabs.items)==2 && a.source_view_content.whole_file)
    close_editor_tab(a,1)
    testing.expect(t,directory_view_active(a) && same_path(a.source_view_selection.path,api))
    text_set(&a.query,"no_such_symbol_in_this_folder")
    _=cached_catalog_tree(a,&a.catalog_filter_expanded,true)
    frame(a)
    testing.expect(t,source_link_smoke_text(a,"No items match the Explorer filters."))
}
