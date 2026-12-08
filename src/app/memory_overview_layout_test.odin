package main

import "core:mem"
import "core:testing"
import e "../engine"
import ui "../ui"

// The Overview page at a window size, with the default side panels.
overview_layout_draw :: proc(a:^Editor,w,h:f32) {
    a.left_width=275; a.right_width=285
    a.graph_workspace={a.left_width,0,w-a.left_width-a.right_width,h}
    // The default split uses the header height measured by the first frame.
    for _ in 0..<2 {
        if a.popup!=.None { ui.capture_root(&a.ui,ui.get_container(&a.ui,popup_title(a.popup))) }
        ui.begin(&a.ui); cleanup_review_ui(a,w,h); popup_ui(a,w,h); ui.end(&a.ui)
    }
}
overview_layout_small :: proc(a:^Editor) {
    if a.popup!=.None { ui.capture_root(&a.ui,ui.get_container(&a.ui,popup_title(a.popup))) }
    cleanup_review_ui(a,900,640); popup_ui(a,900,640)
}
overview_layout_label :: proc(a:^Editor,label:string) -> (pos:ui.Vec2,found:bool) {
    for command in a.ui.commands {
        if text,ok:=command.variant.(ui.Command_Text); ok && text.str==label { return text.pos,true }
    }
    return {},false
}
overview_layout_visible :: proc(a:^Editor) -> i32 {
    ctx:=&a.ui
    window:=ui.get_container(ctx,"Memory overview").rect
    ui.push_id(ctx,"Memory overview"); ui.push_id(ctx,int(a.cleanup_review.overview_section))
    list:=ui.get_container(ctx,"Filtered memory rows").rect
    ui.pop_id(ctx); ui.pop_id(ctx)
    return min(list.y+list.h,window.y+window.h)-list.y
}

@test
memory_overview_rows_stay_visible_in_small_windows :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for fixture in ([]string{"tests/fixtures/memory_overview","tests/fixtures/memory_scope","tests/fixtures/memory_containers"}) {
        a:=path_test_editor(fixture); defer path_test_close(a)
        a.cleanup_review.page=.Overview
        for size in ([][2]f32{{1440,920},{1100,720},{900,640}}) {
            overview_layout_draw(a,size.x,size.y)
            testing.expectf(t,overview_layout_visible(a)>=88,"%s shows %d px of rows at %v",fixture,overview_layout_visible(a),size)
        }
        // A divider the user placed is left alone.
        a.memory_details_share[.Overview]=0.5
        testing.expect_value(t,bottom_panel_height(a,640),memory_tab_height(640)*0.5)
    }
}

@test
memory_overview_actions_share_the_scope_row :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Overview
    for size in ([][2]f32{{1440,920},{900,640}}) {
        overview_layout_draw(a,size.x,size.y)
        labels:=[2]string{"Runtime observations","Review and export"}
        if size.x==900 { labels={"Runtime","Review"} }
        scope,found:=overview_layout_label(a,"Scope · Whole project")
        testing.expect(t,found)
        window:=ui.get_container(&a.ui,"Memory overview").rect
        testing.expect(t,scope.x<window.x+30,"Scope starts near the left edge even in a wide panel")
        for label in labels {
            pos,ok:=overview_layout_label(a,label)
            testing.expectf(t,ok && pos.y==scope.y && pos.x>scope.x,"%s is not beside Scope at %v",label,size)
        }
    }
    // Runtime and Review replace each other.
    path_test_click(t,a,overview_layout_small,"Runtime",true)
    testing.expect(t,v.tracking.panel && !v.reviews.panel)
    path_test_click(t,a,overview_layout_small,"Review",true)
    testing.expect(t,!v.tracking.panel && v.reviews.panel)
    path_test_click(t,a,overview_layout_small,"Scope · Whole project",true)
    testing.expect_value(t,a.popup,Popup.MemoryScope)
    ctx:=&a.ui; dialog:=ui.get_container(ctx,popup_title(.MemoryScope)).rect
    testing.expect(t,dialog.x>0 && dialog.y>0 && dialog.x+dialog.w<900 && dialog.y+dialog.h<640,"The larger dialog fits in a small window")
    x,y:=dialog.x+dialog.w-ctx.style.title_height/2,dialog.y+ctx.style.title_height/2
    ui.input_mouse_down(ctx,x,y,.LEFT); ui.input_mouse_up(ctx,x,y,.LEFT)
    ui.begin(ctx); overview_layout_small(a); ui.end(ctx)
    testing.expect(t,a.popup==.None && !v.tracking.panel && v.reviews.panel)
    testing.expect_value(t,v.scope.projection.reach.scope.kind,e.Memory_Scope_Kind.Project)

    path_test_click(t,a,overview_layout_small,"Runtime",true)
    testing.expect(t,v.tracking.panel && !v.reviews.panel)
    path_test_click(t,a,overview_layout_small,"Runtime",true)
    testing.expect(t,!v.tracking.panel && !v.reviews.panel)
}

@test
memory_map_left_aligns_its_own_toolbar :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_scope"); defer path_test_close(a)
    a.cleanup_review.page=.Map
    overview_layout_draw(a,1440,920)
    scope,found:=overview_layout_label(a,"Scope · Whole project")
    uncertain,shows_uncertain:=overview_layout_label(a,"Uncertain reach (1)")
    map_tab,map_tab_found:=overview_layout_label(a,"Map")
    window:=ui.get_container(&a.ui,"Memory map").rect
    testing.expect(t,found && scope.x<window.x+30 && map_tab_found && scope.y>map_tab.y)
    testing.expect(t,shows_uncertain && uncertain.x>scope.x && uncertain.x<scope.x+220 && uncertain.y==scope.y)
    _,runtime:=overview_layout_label(a,"Runtime observations")
    _,review:=overview_layout_label(a,"Review and export")
    testing.expect(t,!runtime && !review)
}

@test
memory_overview_sections_collapse_to_a_menu :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Overview
    overview_layout_draw(a,1440,920)
    labels:=memory_section_labels(v)
    for label in labels { _,found:=overview_layout_label(a,label); testing.expect(t,found) }
    overview_layout_draw(a,900,640)
    _,tab:=overview_layout_label(a,labels[int(Overview_Section.Owners)])
    testing.expect(t,!tab)
    v.tracking.panel=true
    path_test_click(t,a,overview_layout_small,labels[int(Overview_Section.Warnings)],true)
    if !testing.expect(t,a.popup==.MemoryFilterChoice && v.filter_menu.choice==.Section) { return }
    path_test_click(t,a,overview_layout_small,labels[int(Overview_Section.Owners)],true)
    testing.expect(t,a.popup==.None && v.overview_section==.Owners && !v.tracking.panel)
}
