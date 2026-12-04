package main

import e "../engine"
import gfx "../desktop"

GRAPH_SIDEBAR_WIDTH :: f32(260)
GRAPH_SIDEBAR_MIN_CANVAS :: f32(180)

// The graph header and source panel use this full workspace. Only the canvas
// gives up space to the sidebar, so the Inspector keeps its own fixed region.
graph_workspace_rect :: proc(a:^Editor,w,h:f32) -> gfx.Rectangle {
    width:=max(0,w-a.left_width-a.right_width)
    top:=144+EDITOR_TAB_BAR_HEIGHT+graph_header_extra_height(a,width)
    return {a.left_width,top,width,max(0,h-a.bottom_height-24-top)}
}

graph_sidebar_visible_width :: proc(a:^Editor) -> f32 {
    if a.view_mode==.Source { return 0 }
    if !a.graph_sidebar_open { return 0 }
    remembered:=a.graph_sidebar_width; if remembered<=0 { remembered=GRAPH_SIDEBAR_WIDTH }
    return min(remembered,GRAPH_SIDEBAR_WIDTH,max(0,a.graph_workspace.width-GRAPH_SIDEBAR_MIN_CANVAS))
}

graph_sidebar_rect :: proc(a:^Editor) -> gfx.Rectangle {
    width:=graph_sidebar_visible_width(a); workspace:=a.graph_workspace
    return {workspace.x+workspace.width-width,workspace.y,width,workspace.height}
}

// Keep the hit target larger than the chevron, and clear of the Inspector's
// splitter. Its right edge stays fixed in both the open and closed states.
graph_sidebar_toggle_rect :: proc(a:^Editor) -> gfx.Rectangle {
    workspace:=a.graph_workspace
    width:=min(f32(22),max(0,workspace.width-12))
    height:=min(f32(28),max(0,workspace.height-24))
    return {workspace.x+workspace.width-width-6,workspace.y+12,width,height}
}

graph_sidebar_apply_canvas :: proc(a:^Editor,previous_reserved_width:f32,compensate:=true) {
    previous:=a.canvas
    next:=a.graph_workspace; next.width-=graph_sidebar_visible_width(a)
    if compensate && previous.width>0 && previous.height>0 {
        if graph:=current_graph(a); graph!=nil && graph.zoom>0 {
            // Compensate only the room taken by the sidebar. Ordinary window
            // and splitter resizing retains the existing camera behavior.
            reserved_width:=a.graph_workspace.width-next.width
            graph.pan[0]+=(reserved_width-previous_reserved_width)/(2*canvas_scale(a,graph).x)
        }
    }
    a.canvas=next
}

graph_sidebar_update_layout :: proc(a:^Editor,w,h:f32) {
    previous_reserved_width:=max(0,a.graph_workspace.width-a.canvas.width)
    a.graph_workspace=graph_workspace_rect(a,w,h)
    source_transition:=(a.graph_sidebar_layout_mode==.Source)!=(a.view_mode==.Source)
    graph_sidebar_apply_canvas(a,previous_reserved_width,!source_transition)
    a.graph_sidebar_layout_mode=a.view_mode
}

graph_sidebar_set_open :: proc(a:^Editor,open:bool) {
    if a.graph_sidebar_open==open { return }
    a.persistence.workspace_dirty=true
    previous_reserved_width:=max(0,a.graph_workspace.width-a.canvas.width)
    a.graph_sidebar_open=open
    graph_sidebar_apply_canvas(a,previous_reserved_width)
}

graph_sidebar_gesture_active :: proc(a:^Editor) -> bool {
    return a.splitter!=.None || a.moving || a.grab || a.box_select || a.box_armed ||
        a.cutting || a.lazy || a.drag_catalog || a.wire_node!=0
}

graph_sidebar_shortcut_region :: proc(a:^Editor,mouse:gfx.Vector2) -> bool {
    workspace:=a.graph_workspace
    region:=gfx.Rectangle{workspace.x,44,workspace.width,max(0,workspace.y+workspace.height-44)}
    return gfx.contains(mouse,region)
}

graph_sidebar_input :: proc(a:^Editor) {
    a.graph_sidebar_consumed_input=false
    if a.view_mode==.Source { return }
    if a.popup!=.None || graph_sidebar_gesture_active(a) { return }
    mouse:=gfx.mouse_position(); toggle:=graph_sidebar_toggle_rect(a)
    if toggle.width>0 && toggle.height>0 && gfx.contains(mouse,toggle) && gfx.mouse_pressed(.LEFT) {
        graph_sidebar_set_open(a,!a.graph_sidebar_open)
        a.graph_sidebar_consumed_input=true
        return
    }
    modified:=gfx.key_down(.LCTRL) || gfx.key_down(.RCTRL) ||
        gfx.key_down(.LSHIFT) || gfx.key_down(.RSHIFT) ||
        gfx.key_down(.LALT) || gfx.key_down(.RALT) ||
        gfx.key_down(.LGUI) || gfx.key_down(.RGUI)
    mouse_down:=gfx.mouse_down(.LEFT) || gfx.mouse_down(.RIGHT) || gfx.mouse_down(.MIDDLE)
    if !modified && !mouse_down && a.ui.focus_id==0 && graph_sidebar_shortcut_region(a,mouse) && gfx.key_pressed(.N) {
        graph_sidebar_set_open(a,!a.graph_sidebar_open)
        a.graph_sidebar_consumed_input=true
    }
}

graph_sidebar_blocks_canvas :: proc(a:^Editor,mouse:gfx.Vector2) -> bool {
    if a.graph_sidebar_consumed_input { return true }
    toggle:=graph_sidebar_toggle_rect(a)
    if toggle.width>0 && toggle.height>0 && gfx.contains(mouse,toggle) { return true }
    sidebar:=graph_sidebar_rect(a)
    return sidebar.width>0 && sidebar.height>0 && gfx.contains(mouse,sidebar)
}

graph_sidebar_canvas_input :: proc(a:^Editor) {
    mouse:=gfx.mouse_position()
    if !graph_sidebar_blocks_canvas(a,mouse) { canvas_input(a); return }

    // A gesture can start on the graph and finish over the sidebar. Handle its
    // completion here without testing hidden nodes or starting new gestures.
    if gfx.key_pressed(.ESCAPE) { cancel_canvas_gesture(a); return }
    if a.moving || a.grab { a.last_mouse=mouse }
    if a.grab && gfx.mouse_pressed(.LEFT) { a.grab=false }
    if gfx.mouse_released(.LEFT) {
        a.wire_node=0; a.wire_socket=0; a.wire_output=false
        a.moving=false; a.box_select=false; a.box_armed=false; a.drag_catalog=false
    }
    if gfx.mouse_released(.RIGHT) { a.lazy=false; a.cutting=false }
}

// Content is supplied separately from the edge control, leaving room for future
// sidebar sections and category tabs without changing the canvas geometry.
draw_graph_sidebar :: proc(a:^Editor) {
    sidebar:=graph_sidebar_rect(a)
    if sidebar.width>0 && sidebar.height>0 {
        gfx.fill_rect(sidebar,transmute(gfx.Color)a.ui.style.colors[.WINDOW_BG])
        gfx.line({sidebar.x,sidebar.y},{sidebar.x,sidebar.y+sidebar.height},1,{54,64,81,255})
        _,branch:=branch_sidebar_branch(a)
        if branch!=nil { draw_text("IF / ELSE",sidebar.x+12,sidebar.y+12,16,ink) }
        _,store:=store_sidebar_node(a)
        if store!=nil { draw_text("STORE / DECLARE",sidebar.x+12,sidebar.y+12,16,ink) }
    }
    toggle:=graph_sidebar_toggle_rect(a)
    if toggle.width<=0 || toggle.height<=0 { return }
    hovered:=gfx.contains(gfx.mouse_position(),toggle) && a.popup==.None
    background:=gfx.Color{35,44,57,255}; color:=muted
    if hovered { background={57,78,95,255}; color=ink }
    gfx.fill_rect(toggle,background)
    center:=gfx.Vector2{toggle.x+toggle.width/2,toggle.y+toggle.height/2}
    direction:=f32(-1); if a.graph_sidebar_open { direction=1 }
    tip:=center+gfx.Vector2{direction*3,0}
    gfx.line(center+gfx.Vector2{-direction*3,-5},tip,1.5,color)
    gfx.line(tip,center+gfx.Vector2{-direction*3,5},1.5,color)
}
