package main

import "core:testing"
import ui "../ui"
import gfx "../desktop"

@test
panel_divider_hit_regions_match_visible_strips :: proc(t:^testing.T) {
    a:=new(Editor); defer free(a)
    a.left_width=275; a.right_width=285; a.bottom_height=210
    w,h:=f32(1440),f32(920)
    for divider,id in panel_dividers(a,w,h) {
        if id==.None { continue }
        r:=divider.rect
        middle:=gfx.Vector2{f32(r.x+r.w/2),f32(r.y+r.h/2)}
        testing.expect_value(t,panel_splitter_at(a,middle,w,h),id)
        dx,dy:=f32(ui.SPLITTER_WIDTH/2),f32(0)
        if !divider.vertical { dx,dy=dy,dx }
        for side in ([2]f32{-1,1}) {
            edge:=middle+gfx.Vector2{side*dx,side*dy}
            testing.expect_value(t,panel_splitter_at(a,edge,w,h),id)
            outside:=middle+gfx.Vector2{side*(dx+1),side*(dy+1)}
            testing.expect_value(t,panel_splitter_at(a,outside,w,h),Panel_Divider.None)
        }
        a.popup=.Settings
        testing.expect_value(t,panel_splitter_at(a,middle,w,h),Panel_Divider.None)
        a.popup=.None
    }
}
