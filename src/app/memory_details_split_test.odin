package main

import "core:mem"
import "core:testing"
import ui "../ui"

// The Memory overview keeps its own divider position on each page. List
// pages split evenly by default, so a finding's details fit. The map keeps
// most of the height. Other tabs keep the console height under the graph.
@test
memory_details_split_is_its_own_per_page :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
    a.bottom_height=210
    w,h:=f32(1440),f32(920)
    v:=&a.cleanup_review
    if !testing.expect(t,cleanup_tab_active(a)) { return }

    v.page=.Overview
    even:=memory_tab_height(h)/2
    testing.expect_value(t,bottom_panel_height(a,h),even)
    testing.expect(t,even>a.bottom_height,"list details start larger than the console strip")
    divider:=panel_dividers(a,w,h)[.Bottom]
    testing.expect_value(t,divider.rect.y,i32(h-even-24))
    // The drawn details pane sits right below that divider.
    ui.begin(&a.ui); cleanup_review_ui(a,w,h); ui.end(&a.ui)
    details:=ui.get_container(&a.ui,"Memory details")
    testing.expect(t,details!=nil && details.rect.y==divider.rect.y+ui.SPLITTER_WIDTH)

    v.page=.Map
    testing.expect(t,bottom_panel_height(a,h)<even,"the map keeps most of the height")

    // A chosen share belongs to its page and stays within the limits every
    // bottom panel has.
    v.page=.Overview
    a.memory_details_share[.Overview]=0.3
    testing.expect_value(t,bottom_panel_height(a,h),memory_tab_height(h)*0.3)
    v.page=.Resets
    testing.expect_value(t,bottom_panel_height(a,h),even)
    v.page=.Overview
    a.memory_details_share[.Overview]=0.99
    testing.expect_value(t,bottom_panel_height(a,h),h-BOTTOM_PANEL_TOP_RESERVE)
    a.memory_details_share[.Overview]=0.01
    testing.expect_value(t,bottom_panel_height(a,h),f32(BOTTOM_PANEL_MIN))
    testing.expect_value(t,a.bottom_height,f32(210))

    // Another tab uses the editor's own bottom panel height.
    a.tabs.items[a.tabs.active].map_kind=.None
    testing.expect_value(t,bottom_panel_height(a,h),f32(210))
}
