package main

import "core:fmt"
import "core:math"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Sidebar_Smoke_State :: struct {
    graph,string:e.Id,
    selected:e.Id,
    pan:e.Vec2,
    zoom:f32,
    screen_position:gfx.Vector2,
    divider_size:f32,
    done:bool,
}
sidebar_smoke_state:Sidebar_Smoke_State

sidebar_smoke_hover_graph :: proc(a:^Editor) { smoke_mouse({a.canvas.x+30,a.canvas.y+a.canvas.height-30}) }
sidebar_smoke_hover_arrow :: proc(a:^Editor) {
    r:=graph_sidebar_toggle_rect(a); smoke_mouse({r.x+r.width/2,r.y+r.height/2})
}
sidebar_smoke_hover_panel :: proc(a:^Editor) {
    r:=graph_sidebar_rect(a); smoke_mouse({r.x+r.width/2,r.y+r.height/2})
}
sidebar_smoke_geometry :: proc(a:^Editor,open:bool) {
    w,h:=f32(gfx.window_width()),f32(gfx.window_height()); area:=a.graph_workspace; panel:=graph_sidebar_rect(a); arrow:=graph_sidebar_toggle_rect(a)
    smoke_expect(a.graph_sidebar_open==open,"N sidebar has the expected expanded state")
    smoke_expect(area.x>=0 && area.y>=0 && area.x+area.width<=w && area.y+area.height<=h,"Graph workspace remains inside the resized window")
    smoke_expect(math.abs(area.x+area.width-(w-a.right_width))<1,"Graph workspace ends at the Inspector's left boundary")
    smoke_expect(arrow.width>0 && arrow.height>0 && gfx.overlaps(arrow,area),"A visible chevron remains at the graph's right edge")
    if open {
        smoke_expect(panel.width>0 && panel.height==area.height && panel.y==area.y,"Expanded sidebar is a full-height graph region")
        smoke_expect(math.abs(panel.x+panel.width-(w-a.right_width))<1 && math.abs(a.canvas.x+a.canvas.width-panel.x)<1,"Sidebar sits between graph canvas and Inspector without overlap")
        smoke_expect(a.canvas.width>0 && a.canvas.x==area.x && a.canvas.y==area.y && a.canvas.height==area.height,"Canvas contracts horizontally while the sidebar is expanded")
        for command in a.ui.commands {
            text,ok:=command.variant.(ui.Command_Text); if !ok { continue }
            point:=gfx.Vector2{f32(text.pos[0]),f32(text.pos[1])}
            smoke_expect(!gfx.contains(point,panel),"Sidebar contains no placeholder text or tabs")
        }
    } else { smoke_expect(a.canvas==area,"Collapsed sidebar returns the entire graph workspace to the canvas") }
}
sidebar_smoke_capture :: proc(a:^Editor,name:string) {
    path:=e.join_path(a.root,name)
    smoke_expect(e.validate_local_output(a.local_root,path)=="" && capture_editor(a,path),"Sidebar screenshot stays inside its local smoke project")
}

sidebar_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&sidebar_smoke_state; if s.done { return }
    if frame>0 && frame<144 { smoke_mouse(smoke_pointer) }
    g:=current_graph(a)
    if frame>=144 {
        r:=a.canvas
        switch (frame-144)%9 {
        case 0:
            if frame==144 { a.compact_visual_code=true } else { switch_view_mode(a,.Relationships) }
            g=current_graph(a); g.zoom=.75; s.pan=g.pan
            smoke_mouse({r.x+r.width-6,r.y+r.height-5}); smoke_button(.MIDDLE,true)
        case 1: smoke_mouse(gfx.mouse_position()+gfx.Vector2{12,11})
        // Leave the next frame to SDL, including its native warp notification.
        case 3: smoke_mouse({r.x-7,r.y-5})
        case 4: smoke_mouse(gfx.mouse_position()+gfx.Vector2{r.width+12,r.height+11})
        case 5:
            smoke_mouse(gfx.mouse_position()+gfx.Vector2{3,4}); smoke_button(.MIDDLE,false)
            sidebar_smoke_hover_panel(a)
        case 6: smoke_button(.MIDDLE,true)
        case 7: sidebar_smoke_hover_graph(a)
        case 8: smoke_button(.MIDDLE,false)
        }
        return
    }
    switch frame {
    case 0:
        s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.string=e.create_node(&a.project,g,.Literal,g.root_scope,{-200,-130},"string"); e.node_by_id(g,s.string).value=""
        entry:=e.scope_by_id(g,g.root_scope).entry; e.node_by_id(g,entry).position={-410,-130}
        a.selected=s.string; a.selection[s.string]=true; g.pan={}; g.zoom=1; a.framed=true
        a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(e.absolute_path("tests/fixtures/declarations"),&a.project.config)
    case 1,2: sidebar_smoke_hover_graph(a)
    case 3: smoke_key(.N,true)
    case 4: smoke_key(.N,false)
    case 6: smoke_key(.N,true)
    case 7: smoke_key(.N,false)
    case 9,10: sidebar_smoke_hover_arrow(a)
    case 11: smoke_button(.LEFT,true)
    case 12: smoke_button(.LEFT,false)
    case 14,15:
        sidebar_smoke_hover_panel(a); s.pan=g.pan; s.zoom=g.zoom; s.selected=a.selected
    case 16: smoke_button(.LEFT,true)
    case 17: smoke_button(.LEFT,false)
    case 19: smoke_button(.MIDDLE,true)
    case 20: smoke_mouse(smoke_pointer+gfx.Vector2{24,12})
    case 21: smoke_button(.MIDDLE,false)
    case 23: gfx.scroll_event(1)
    case 25,26: sidebar_smoke_hover_arrow(a)
    case 27: smoke_button(.LEFT,true)
    case 28: smoke_button(.LEFT,false)
    case 30,31:
        r:=string_value_rect(a,g,e.node_by_id(g,s.string)); smoke_mouse({r.x+r.width/2,r.y+r.height/2})
    case 32: smoke_button(.LEFT,true)
    case 33: smoke_button(.LEFT,false)
    case 34: smoke_key(.N,true); smoke_text(a,"n")
    case 35: smoke_key(.N,false)
    case 37: smoke_key(.RETURN,true)
    case 38: smoke_key(.RETURN,false)
    case 40,41: sidebar_smoke_hover_graph(a)
    case 42: smoke_button(.LEFT,true)
    case 43: smoke_button(.LEFT,false)
    case 44: smoke_key(.LCTRL,true); smoke_key(.N,true)
    case 45: smoke_key(.LCTRL,false); smoke_key(.N,false)
    case 47: fill_settings(a); a.popup=.Settings
    case 49: smoke_key(.N,true)
    case 50: smoke_key(.N,false)
    case 52,53: sidebar_smoke_hover_arrow(a)
    case 54: smoke_button(.LEFT,true)
    case 55: smoke_button(.LEFT,false)
    case 57: smoke_key(.ESCAPE,true)
    case 58: smoke_key(.ESCAPE,false)
    case 60,61: smoke_mouse({f32(gfx.window_width())-a.right_width+30,100})
    case 62: smoke_key(.N,true)
    case 63: smoke_key(.N,false)
    case 65: switch_view_mode(a,.Relationships); a.ui.focus_id=0
    case 66,67: sidebar_smoke_hover_graph(a)
    case 68: smoke_key(.N,true)
    case 69: smoke_key(.N,false)
    case 71: sidebar_smoke_hover_panel(a); smoke_key(.N,true)
    case 72: smoke_key(.N,false)
    case 74,75: sidebar_smoke_hover_arrow(a)
    case 76: smoke_button(.LEFT,true)
    case 77: smoke_button(.LEFT,false)
    case 79: switch_view_mode(a,.VisualCode); a.ui.focus_id=0
    case 81: gfx.set_window_size(900,680)
    case 84,85: sidebar_smoke_hover_arrow(a)
    case 86: smoke_button(.LEFT,true)
    case 87: smoke_button(.LEFT,false)
    case 89,90: sidebar_smoke_hover_arrow(a)
    case 91: smoke_button(.LEFT,true)
    case 92: smoke_button(.LEFT,false)
    case 94: gfx.set_window_size(1440,920)
    case 98,99:
        r:=node_rect(a,g,e.node_by_id(g,s.string)); smoke_mouse({r.x+20,r.y+12})
    case 100: smoke_button(.LEFT,true)
    case 101: sidebar_smoke_hover_panel(a)
    case 102: smoke_button(.LEFT,false)
    case 104: e.node_by_id(g,s.string).position={-200,-130}
    case 106,107:
        r:=node_rect(a,g,e.node_by_id(g,s.string)); smoke_mouse({r.x+20,r.y+12})
    case 108: smoke_key(.G,true)
    case 109: smoke_key(.G,false)
    case 110: sidebar_smoke_hover_panel(a)
    case 111: smoke_key(.ESCAPE,true)
    case 112: smoke_key(.ESCAPE,false)
    case 115,116: smoke_mouse(smoke_socket(a,g,s.string,true,0))
    case 117: smoke_button(.LEFT,true)
    case 118: sidebar_smoke_hover_panel(a)
    case 119: smoke_button(.LEFT,false)
    case 122,123: sidebar_smoke_hover_graph(a)
    case 124: smoke_button(.LEFT,true)
    case 125: sidebar_smoke_hover_panel(a)
    case 126: smoke_button(.LEFT,false)
    }
    if frame>=131 && frame<143 {
        divider:=Panel_Divider(1+(frame-131)/4)
        phase:=(frame-131)%4
        r:=panel_dividers(a,f32(gfx.window_width()),f32(gfx.window_height()))[divider].rect
        switch phase {
        case 0:
            smoke_mouse({f32(r.x+r.w/2),f32(r.y+r.h/2)})
            s.divider_size=sidebar_smoke_divider_size(a,divider)
        case 1: smoke_button(.LEFT,true)
        case 2:
            if divider==.Bottom { smoke_mouse(smoke_pointer+gfx.Vector2{0,-18}) }
            else { smoke_mouse(smoke_pointer+gfx.Vector2{18 if divider==.Explorer else -18,0}) }
        case 3: smoke_button(.LEFT,false)
        }
    }
}

sidebar_smoke_divider_size :: proc(a:^Editor,divider:Panel_Divider) -> f32 {
    switch divider {
    case .Explorer: return a.left_width
    case .Inspector: return a.right_width
    case .Bottom: return a.bottom_height
    case .None: return 0
    }
    return 0
}

sidebar_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&sidebar_smoke_state; g:=current_graph(a)
    if frame>=144 {
        phase:=(frame-144)%9; r:=a.canvas
        expected:=e.Vec2{}
        switch phase {
        case 1,2: expected={12,11}
        case 3: expected={-1,0}
        case 4: expected={r.width+11,r.height+11}
        case 5,6,7,8: expected={r.width+14,r.height+15}
        }
        actual:=(g.pan-s.pan)*canvas_scale(a,g)
        smoke_expect(gfx.distance(actual,expected)<0.01,"Pan follows only physical travel across repeated horizontal and vertical wraps")
        if phase>=1 && phase<=4 {
            local:=gfx.mouse_position()-gfx.Vector2{r.x,r.y}
            target:=gfx.Vector2{6,6}
            if phase==3 { target={r.width-7,r.height-5} }
            if phase==4 { target={5,6} }
            smoke_expect(gfx.distance(local,target)<0.01,"Cursor wraps to the opposite edges of the visible canvas")
        }
        if phase>=5 { smoke_expect(!a.canvas_middle_drag,"Releasing the pan or starting in the sidebar leaves the graph uncaptured") }
        if frame==161 { s.done=true; fmt.println("Sidebar and continuous pan smoke passed in compact Visual Code and Relationships."); return true }
        return false
    }
    if frame>=131 && frame<143 {
        divider:=Panel_Divider(1+(frame-131)/4)
        phase:=(frame-131)%4
        size:=sidebar_smoke_divider_size(a,divider)
        cursor:=gfx.MouseCursor.RESIZE_NS if divider==.Bottom else gfx.MouseCursor.RESIZE_EW
        smoke_expect(a.mouse_cursor==cursor,"Divider hover and drag display the matching resize pointer")
        smoke_expect(size==s.divider_size+(18 if phase>=2 else 0),"A grip press preserves the size and a drag moves the boundary by the pointer delta")
        if phase==1 || phase==2 { smoke_expect(a.splitter==divider,"Resize captures only the grabbed divider") }
        else { smoke_expect(a.splitter==.None,"Hover and release leave the divider uncaptured") }
        if frame==135 { sidebar_smoke_capture(a,"divider-hover.png") }
    }
    switch frame {
    case 2:
        sidebar_smoke_geometry(a,false); sidebar_smoke_capture(a,"sidebar-closed.png")
        r:=node_rect(a,g,e.node_by_id(g,s.string)); s.screen_position={r.x,r.y}
    case 5:
        sidebar_smoke_geometry(a,true); sidebar_smoke_capture(a,"sidebar-open.png")
        r:=node_rect(a,g,e.node_by_id(g,s.string)); smoke_expect(math.abs(r.x-s.screen_position.x)<.5 && math.abs(r.y-s.screen_position.y)<.5,"Opening sidebar preserves visible node screen position")
    case 8:
        sidebar_smoke_geometry(a,false)
        r:=node_rect(a,g,e.node_by_id(g,s.string)); smoke_expect(math.abs(r.x-s.screen_position.x)<.5 && math.abs(r.y-s.screen_position.y)<.5,"Closing sidebar preserves visible node screen position")
    case 13: sidebar_smoke_geometry(a,true); smoke_expect(!a.box_select && !a.moving && a.selected==s.string,"Expand-chevron click does not select or drag nodes beneath it")
    case 18: smoke_expect(a.selected==s.selected && !a.box_select && !a.moving && !a.grab,"Empty sidebar absorbs graph selection and dragging")
    case 22: smoke_expect(g.pan==s.pan && a.selected==s.selected,"Middle-mouse movement inside the sidebar does not pan the graph")
    case 24: smoke_expect(g.zoom==s.zoom && g.pan==s.pan,"Wheel input over the sidebar does not zoom the graph")
    case 29: sidebar_smoke_geometry(a,false); smoke_expect(!a.box_select && !a.moving && a.selected==s.selected,"Collapse-chevron click does not pass through to the expanded canvas")
    case 36: smoke_expect(!a.graph_sidebar_open && a.ui.focus_id!=0 && e.node_by_id(g,s.string).value=="n","Typing N in a focused node text field edits its string without toggling the sidebar")
    case 46: smoke_expect(!a.graph_sidebar_open,"Ctrl+N is distinct from the unmodified sidebar shortcut")
    case 51,56: smoke_expect(a.popup==.Settings && !a.graph_sidebar_open,"Open modal blocks sidebar keyboard and chevron actions")
    case 59: smoke_expect(a.popup==.None,"Escape closes the test modal")
    case 64: smoke_expect(!a.graph_sidebar_open,"N over Inspector does not toggle the graph sidebar")
    case 70:
        smoke_expect(a.view_mode==.Relationships && relation_view(a),"Sidebar keyboard toggle also works in Relationships")
        sidebar_smoke_geometry(a,true); sidebar_smoke_capture(a,"sidebar-relations.png")
    case 73: sidebar_smoke_geometry(a,false)
    case 78: sidebar_smoke_geometry(a,true)
    case 80: smoke_expect(a.view_mode==.VisualCode && !a.viewing && g.id==s.graph && a.graph_sidebar_open,"Returning to Visual Code retains sidebar expansion")
    case 83: sidebar_smoke_geometry(a,true); sidebar_smoke_capture(a,"sidebar-narrow.png")
    case 88: sidebar_smoke_geometry(a,false)
    case 93: sidebar_smoke_geometry(a,true)
    case 97:
        sidebar_smoke_geometry(a,true); smoke_expect(e.node_by_id(g,s.string).value=="n","Sidebar toggles and resizing preserve graph content")
    case 100: smoke_expect(a.moving,"Native node header press starts a graph drag")
    case 103: smoke_expect(!a.moving && !a.grab && !a.box_select,"A graph drag released over the sidebar terminates its gesture")
    case 108: smoke_expect(a.grab,"G starts a graph grab before crossing into the sidebar")
    case 113: smoke_expect(!a.grab && !a.moving && e.node_by_id(g,s.string).position==e.Vec2{-200,-130},"Escape over the sidebar cancels a graph grab and restores node position")
    case 117: smoke_expect(a.wire_node==s.string,"Socket press starts a native graph wire")
    case 120: smoke_expect(a.wire_node==0 && a.popup==.None && len(g.links)==0,"Dropping a wire on the empty sidebar cancels it without opening Add or making a connection")
    case 124: smoke_expect(a.box_select,"Blank graph press starts box selection")
    case 127: smoke_expect(!a.box_select && !a.box_armed && !a.moving,"Box selection released over sidebar clears its gesture state")
    case 143:
        sidebar_smoke_geometry(a,true); smoke_expect(e.node_by_id(g,s.string).value=="n","Gesture completion preserves string content")

    }
    return false
}
