package main

import "core:fmt"
import "core:encoding/json"
import "core:path/filepath"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Menu_Category :: enum { File, Edit, View, Build, Help }
Menu_Command :: enum {
    Open, OpenRecent, ProjectAccess, Save, NewFile, NewDirectory, NewProcedure, Exit,
    Undo, Redo, Settings, Relationships, VisualCode, Source, ProjectPackages, ProjectOverview, MemoryOverview, ReadOnlyContracts, FitAll, ResetLayout, Sidebar, Refresh,
    Generate, Check, Build, Run, Stop, Shortcuts, CopyReviewDraft,
}
Menu_Item :: struct { command:Menu_Command, label, shortcut:string }
Main_Menu_State :: struct {
    category:Menu_Category,
    anchors:[Menu_Category]ui.Rect,
    selected:int,
    opened:ui.Frame_Index,
    keyboard,dismiss:bool,
    recent_open:bool,
    recent_selected:int,
}
menu_file := [?]Menu_Item{
    {.Open,"Open project…","Ctrl+O"}, {.OpenRecent,"Open Recent",""}, {.NewFile,"New file…",""}, {.NewDirectory,"New directory…",""},
    {.NewProcedure,"New procedure…",""}, {.ProjectAccess,"Project mode: Writable",""}, {.Save,"Save","Ctrl+S"}, {.Exit,"Exit",""},
}
menu_explore_file := [?]Menu_Item{
    {.Open,"Open source…","Ctrl+O"}, {.OpenRecent,"Open Recent",""}, {.ProjectAccess,"Project mode: Read-only",""},
    {.Save,"Save","Ctrl+S"}, {.Exit,"Exit",""},
}
menu_edit := [?]Menu_Item{{.Undo,"Undo","Ctrl+Z"}, {.Redo,"Redo","Ctrl+Y"}, {.Settings,"Settings…",""}, {.CopyReviewDraft,"Copy review draft",""}}
menu_view := [?]Menu_Item{
    {.Relationships,"Relationships",""}, {.VisualCode,"Visual Code",""}, {.Source,"Source",""},
    {.ProjectPackages,"Project packages",""}, {.ProjectOverview,"Project overview",""}, {.MemoryOverview,"Memory overview",""},
    {.ReadOnlyContracts,"Read-only contracts",""},
    {.FitAll,"Fit all nodes","Home"}, {.ResetLayout,"Reset node layout",""}, {.Sidebar,"Toggle graph sidebar","N"}, {.Refresh,"Refresh index",""},
}
menu_build := [?]Menu_Item{
    {.Generate,"Generate Odin",""}, {.Check,"Check",""}, {.Build,"Build",""}, {.Run,"Run","F5"}, {.Stop,"Stop",""},
}
menu_help := [?]Menu_Item{{.Shortcuts,"Keyboard shortcuts",""}}

main_menu_items :: proc(a:^Editor,category:Menu_Category) -> []Menu_Item {
    switch category {
    case .File: return menu_explore_file[:] if a.explore_only else menu_file[:]
    case .Edit: return menu_edit[:]
    case .View: return menu_view[:]
    case .Build: return menu_build[:]
    case .Help: return menu_help[:]
    }
    return nil
}

main_menu_enabled :: proc(a:^Editor,command:Menu_Command) -> bool {
    #partial switch command {
    case .OpenRecent: return len(a.recent_projects)>0
    case .ProjectAccess: return PROJECT_AUTHORING_ENABLED && !a.protected_project && a.root!="" &&
        (a.process_job==nil || e.job_done(a.process_job))
    case .Undo: return len(a.history.undo)>0
    case .Redo: return len(a.history.redo)>0
    case .NewFile,.NewDirectory,.NewProcedure: return !a.explore_only && !a.protected_project
    case .Save: return !a.protected_project
    case .CopyReviewDraft: return review_draft_pending(a) && a.review_draft.reason.length>0
    case .ProjectPackages,.ProjectOverview,.ReadOnlyContracts: return a.catalog!=nil
    case .MemoryOverview: return memory_overview_available(a)
    case .Relationships,.VisualCode,.Source:
        // Switching projections needs the current bookmark's resolved selection.
        if cleanup_tab_active(a) || state_page(a)!=nil || a.workspace_to_restore!=nil && a.tabs.items[a.tabs.active].workspace_tab!=nil { return false }
        if command==.Relationships { return relationships_view_available(a) }
        if command==.VisualCode { return visual_code_view_available(a) }
        return true
    case .FitAll,.ResetLayout: g:=current_graph(a); return a.view_mode!=.Source && g!=nil && len(g.nodes)>0
    case .Sidebar: return a.view_mode!=.Source
    case .Check,.Build,.Run: return !a.explore_only && !a.protected_project && (a.process_job==nil || e.job_done(a.process_job))
    case .Generate: return !a.explore_only && !a.protected_project
    case .Stop: return a.process_job!=nil && !e.job_done(a.process_job)
    }
    return true
}

// History replaces the document arena, so capture the settings by value
// before the old strings and arrays are released.
history_settings :: proc(a:^Editor) -> string {
    context.allocator=context.temp_allocator
    data,_:=json.marshal(a.project.config)
    return string(data)
}
menu_history_step :: proc(a:^Editor,redo:bool) {
    before:=history_settings(a)
    if !editor_history_step(a,redo) { return }
    if a.viewing && a.view_key!="" {
        a.restored_layout={}
        _=e.apply_layout(&a.project,projected_layout_key(a),&a.view)
    }
    a.dirty=true; a.inspect_id=0; a.selected=0; clear(&a.selection)
    a.node_input_edit={}; a.node_name_edit={}; a.node_type_edit={}; a.node_string_edit={}
    if before!=history_settings(a) { refresh_index(a) }
}

main_menu_run :: proc(a:^Editor,command:Menu_Command) {
    switch command {
    case .OpenRecent: return // Navigation is handled inside the File menu.
    case .Open: a.open_project_at=a.root
    case .ProjectAccess: toggle_project_access(a)
    case .NewFile: explorer_create_under_selection(a,.File)
    case .NewDirectory: explorer_create_under_selection(a,.Directory)
    case .NewProcedure:
        text_set(&a.edit_name,"new_proc"); text_set(&a.params,""); text_set(&a.results,"")
        text_set(&a.package_dir,"."); text_set(&a.package_name,"main"); a.popup=.NewGraph
    case .Save: save_workspace(a)
    case .CopyReviewDraft: copy_review_draft(a)
    case .Exit: gfx.request_close()
    case .Undo,.Redo: menu_history_step(a,command==.Redo)
    case .Settings: fill_settings(a); a.popup=.Settings
    case .ProjectPackages: a.tabs.request={kind=.Packages}
    case .ProjectOverview: a.tabs.request={kind=.Overview}
    case .ReadOnlyContracts: state_request(a,{contracts=true})
    case .MemoryOverview: a.tabs.request={kind=.MemoryOverview}
    case .Relationships: switch_view_mode(a,.Relationships)
    case .VisualCode: switch_view_mode(a,.VisualCode)
    case .Source: switch_view_mode(a,.Source)
    case .FitAll: frame_graph(a,false)
    case .ResetLayout: reset_node_layout(a)
    case .Sidebar: graph_sidebar_set_open(a,!a.graph_sidebar_open)
    case .Refresh: refresh_index(a)
    case .Generate: _=generate_project(a,true)
    case .Check: start_compiler(a,.Check)
    case .Build: start_compiler(a,.Build)
    case .Run: start_compiler(a,.Build,true)
    case .Stop: e.stop_job(a.process_job); a.status="Stop requested"
    case .Shortcuts: a.popup=.KeyboardHelp
    }
}

menu_move_selection :: proc(a:^Editor,items:[]Menu_Item,direction:int) {
    index:=a.main_menu.selected
    if index<0 && direction<0 { index=0 }
    for _ in 0..<len(items) {
        index=(index+direction+len(items))%len(items)
        if main_menu_enabled(a,items[index].command) { a.main_menu.selected=index; return }
    }
    a.main_menu.selected= -1
}

open_main_menu :: proc(a:^Editor,category:Menu_Category,keyboard:bool) {
    if category==.File { refresh_recent_projects(a) }
    m:=&a.main_menu
    m.recent_open=false; m.recent_selected= -1
    m.category=category; m.selected= -1; m.keyboard=keyboard; m.dismiss=false; m.opened=a.ui.frame
    if keyboard { menu_move_selection(a,main_menu_items(a,category),1) }
    ui.set_focus(&a.ui,0); a.ui.active=0
    a.popup=.MainMenu
}

toolbar :: proc(a:^Editor,w:f32) {
    ctx:=&a.ui
    height :: 44
    if !panel(ctx,"Toolbar",{0,0,w,height},background=.CHROME) { return }; defer ui.end_window(ctx)
    ui.draw_rect(ctx,{0,height-1,i32(w),1},ctx.style.colors[.BORDER])
    layout:=ui.get_layout(ctx)
    body:=layout.body
    views:=[?]struct { command:Menu_Command, tab:Tab_Action, label:string, icon:ui.Icon }{
        {.ProjectPackages,.Packages,"Project packages",.FOLDER},
        {.ProjectOverview,.Overview,"Project overview",.BRAND},
        {.MemoryOverview,.MemoryOverview,"Memory overview",.MEMORY},
    }
    spacing:=ctx.style.spacing
    widths:=[7]i32{35,48,48,52,54,50,-1}
    read_only_label :: "Read-only"
    if a.explore_only { widths[4],widths[5]=50,ctx.text_width(ctx.style.font,read_only_label)+16 }
    menu_width:=i32(len(widths)-1)*spacing
    for width in widths[:len(widths)-1] { menu_width+=width }
    view_widths:[len(views)]i32
    view_gaps:=i32(len(views)-1)*spacing
    views_width:=view_gaps
    for view,i in views {
        view_widths[i]=ctx.text_width(ctx.style.font,view.label)+2*ctx.style.padding+12
        views_width+=view_widths[i]
    }
    compact:=menu_width+views_width>body.w
    if compact {
        icon_width:=clamp((body.w-view_gaps)/i32(len(views)),0,32)
        for &width in view_widths { width=icon_width }
        views_width=view_gaps+i32(len(views))*icon_width
    }
    views_x:=body.x+body.w-views_width
    width_before_views:=max(0,views_x-spacing-body.x)
    views_below:=menu_width+views_width>body.w
    left:=body
    if !views_below { left.w=width_before_views }
    brand_extra :: 108-35
    if !compact && left.w>=menu_width+brand_extra { widths[0]+=brand_extra; menu_width+=brand_extra }
    // Give progress its own line when it would be squeezed between the menus and views.
    stacked:=left.w-menu_width<240 || views_below
    control_height:=i32(28)
    layout.next_row+=3
    if stacked { control_height=22; layout.next_row=1-body.y }
    view_rect:=ui.Rect{views_x,body.y+layout.next_row,0,control_height}
    if views_below { view_rect.y,view_rect.h=23,height-24 }
    if stacked { left.y=0; left.h=24 }
    ui.push_clip_rect(ctx,left)
    ui.layout_row(ctx,widths[:],control_height)
    toolbar_brand(ctx)
    if gfx.key_pressed(.F10) && a.popup==.None { open_main_menu(a,.File,true) }
    m:=&a.main_menu
    for category in Menu_Category {
        if category==.Build && a.explore_only { continue }
        r:=ui.intersection(ui.layout_next(ctx),left); m.anchors[category]=r
        labels:=[Menu_Category]string{.File="File",.Edit="Edit",.View="View",.Build="Build",.Help="Help"}
        label:=labels[category]; id:=ui.get_id(ctx,label)
        if a.popup==.None {
            if ui.button_pressed(ctx,id,r) { open_main_menu(a,category,!gfx.mouse_pressed(.LEFT)) }
        } else if a.popup==.MainMenu && m.opened!=ctx.frame {
            if gfx.mouse_pressed(.LEFT) && ui.contains(r,ctx.press_point) {
                if category==m.category { m.dismiss=true } else { open_main_menu(a,category,false) }
            } else if !gfx.mouse_pressed(.LEFT) && ctx.mouse_delta!={} && ui.contains(r,ctx.mouse_pos) && category!=m.category {
                open_main_menu(a,category,false)
            }
        }
        if a.popup==.MainMenu && category==m.category { ui.draw_surface(ctx,r,ctx.style.colors[.SELECTION_BG]) }
        else { ui.draw_control_frame(ctx,id,r,.BUTTON,{.FLAT}) }
        ui.draw_control_text(ctx,label,r,.TEXT,{.ALIGN_CENTER})
    }
    if a.explore_only {
        slot:=ui.layout_next(ctx)
        height:=min(slot.h,ctx.text_height(ctx.style.font)+6)
        badge:=ui.Rect{slot.x,slot.y+(slot.h-height)/2,slot.w,height}
        ui.draw_surface(ctx,badge,ctx.style.colors[.BORDER])
        ui.draw_surface(ctx,{badge.x+1,badge.y+1,badge.w-2,badge.h-2},ctx.style.colors[.ACCENT],2)
        ui.draw_control_text(ctx,read_only_label,badge,.ON_ACCENT,{.ALIGN_CENTER})
    }
    caption:=ui.intersection(ui.layout_next(ctx),left)
    ui.pop_clip_rect(ctx)
    if stacked { caption={body.x,23,body.w,height-23} }
    if views_below { caption.w=width_before_views }
    stage,completed,total:=project_loading_progress(a)
    if stage!="" { draw_job_progress(ctx,caption,stage,completed,total) }
    else { ui.draw_control_text(ctx,a.root,caption,.SECONDARY_TEXT) }

    active_view:=Tab_Action.None
    if a.tabs.active>=0 && a.tabs.active<len(a.tabs.items) { active_view=a.tabs.items[a.tabs.active].map_kind }
    for view,i in views {
        view_rect.w=view_widths[i]
        ui.layout_set_next(ctx,view_rect,false)
        options:=ui.Options{.ALIGN_CENTER}
        if !main_menu_enabled(a,view.command) { options+={.NO_INTERACT} }
        if active_view==view.tab { options+={.SELECTED} }
        label,icon:=view.label,ui.Icon.NONE
        if compact { label,icon="",view.icon }
        if .SUBMIT in ui.button(ctx,label,icon,options) && a.popup==.None { main_menu_run(a,view.command) }
        view_rect.x+=view_rect.w+spacing
    }
}

main_menu_popup :: proc(a:^Editor,w,h:f32) {
    ctx:=&a.ui; m:=&a.main_menu
    fresh:=m.opened==ctx.frame
    if m.dismiss || !fresh && (gfx.key_pressed(.F10) || !gfx.focused() || gfx.mouse_released(.RIGHT) || gfx.mouse_pressed(.MIDDLE)) {
        close_popup(a); return
    }
    items:=main_menu_items(a,m.category)
    recent_row:= -1
    for item,i in items { if item.command==.OpenRecent { recent_row=i; break } }
    was_open:=m.recent_open
    right:=gfx.key_pressed(.RIGHT)
    selecting_recent:=recent_row>=0 && m.selected==recent_row && len(a.recent_projects)>0
    if !fresh && m.recent_open && (gfx.key_pressed(.LEFT) || gfx.key_pressed(.ESCAPE)) {
        m.recent_open=false; m.keyboard=true
    } else if !fresh && right && selecting_recent {
        m.recent_open=true; m.recent_selected=0; m.keyboard=true
    } else if !fresh && !m.recent_open && (gfx.key_pressed(.LEFT) || right) {
        direction:=1 if right else -1
        category:=m.category
        for {
            category=Menu_Category((int(category)+direction+len(Menu_Category))%len(Menu_Category))
            if category!=.Build || !a.explore_only { break }
        }
        open_main_menu(a,category,true); fresh=true
        items=main_menu_items(a,category)
    }

    anchor:=m.anchors[m.category]
    width:=min(238,max(1,i32(w)-8))
    top:=min(anchor.y+anchor.h+2,max(0,i32(h)-1))
    rect:=ui.Rect{clamp(anchor.x,0,max(0,i32(w)-width)),top,width,min(2*MENU_PADDING+i32(len(items))*MENU_ROW_HEIGHT,max(1,i32(h)-top-4))}
    parent:=ui.get_container(ctx,popup_title(.MainMenu))
    child:=ui.get_container(ctx,"Recent locations")
    recent_y:=rect.y+MENU_PADDING+i32(recent_row)*MENU_ROW_HEIGHT-parent.scroll.y
    child_rect:=recent_menu_rect(rect,recent_y,i32(w),i32(h),len(a.recent_projects))
    if m.recent_open {
        // The menu bar captures input before the editor panels run. Route each
        // pointer event to its own menu, including when a press and release differ.
        if ui.contains(child_rect,ctx.mouse_pos) { ctx.hover_root=child }
        if ui.contains(child_rect,ctx.press_point) { ctx.press_root=child }
        if ui.contains(child_rect,ctx.release_point) { ctx.release_root=child }
    }
    if !fresh && gfx.mouse_pressed(.LEFT) && !ui.contains(rect,ctx.press_point) &&
       !(m.recent_open && ui.contains(child_rect,ctx.press_point)) { close_popup(a); return }
    if !fresh && ctx.mouse_delta!={} && m.recent_open==was_open { m.keyboard=false }
    if !fresh && (gfx.key_pressed(.DOWN) || gfx.key_pressed(.UP)) {
        direction:=1 if gfx.key_pressed(.DOWN) else -1
        m.keyboard=true
        if m.recent_open {
            count:=len(a.recent_projects)
            if m.recent_selected<0 && direction<0 { m.recent_selected=0 }
            m.recent_selected=(m.recent_selected+direction+count)%count
        } else { menu_move_selection(a,items,direction) }
    }
    padding,spacing:=ctx.style.padding,ctx.style.spacing
    ctx.style.padding=MENU_PADDING; ctx.style.spacing=0
    defer { ctx.style.padding=padding; ctx.style.spacing=spacing }
    chosen:=-1
    access_hovered:=false
    enter:=gfx.key_pressed(.RETURN) || gfx.key_pressed(.KP_ENTER) || gfx.key_pressed(.SPACE)
    begin_command_list(ctx,popup_title(.MainMenu),rect,items_count=len(items),row_height=MENU_ROW_HEIGHT,
                       selected=m.selected if m.keyboard else -1,reset=fresh,w=i32(w),h=i32(h))
    for item,index in items {
        row(ctx,MENU_ROW_HEIGHT); r:=ui.layout_next(ctx); id:=ui.get_id(ctx,index)
        enabled:=main_menu_enabled(a,item.command)
        hovered:=ui.hot(ctx,r)
        if item.command==.ProjectAccess && hovered && !PROJECT_AUTHORING_ENABLED { access_hovered=true }
        if hovered && !m.keyboard {
            m.selected=index if enabled else -1
            if item.command==.OpenRecent && enabled {
                if !m.recent_open { m.recent_selected= -1 }; m.recent_open=true
            } else { m.recent_open=false }
        }
        active:=enabled && (hovered && !m.keyboard || (m.keyboard || m.recent_open) && m.selected==index)
        menu_draw_row(ctx,r,item.label,item.shortcut,enabled,active)
        if item.command==.OpenRecent {
            ui.draw_icon(ctx,.ARROW_RIGHT,{r.x+r.w-24,r.y,20,r.h},ctx.style.colors[.TEXT if enabled else .DISABLED_TEXT])
            child_rect=recent_menu_rect(rect,r.y,i32(w),i32(h),len(a.recent_projects))
        }
        if !fresh && enabled {
            if ui.pressed_over(ctx,r) { ctx.active=id }
            activate:=ctx.active==id && ui.released_over(ctx,r) || !was_open && (m.keyboard || hovered) && m.selected==index && enter
            if activate {
                if item.command==.OpenRecent { m.recent_open=true; if enter { m.recent_selected=0; m.keyboard=true } }
                else { chosen=index }
            }
        }
    }
    ui.end_window(ctx)
    if chosen>=0 { close_popup(a); main_menu_run(a,items[chosen].command); return }
    if m.recent_open { recent_menu_ui(a,child_rect,!was_open,enter,i32(w),i32(h)) }
    else { child.open=false }
    if access_hovered { project_access_tooltip(ctx,i32(w),i32(h)-24) }
}

project_access_tooltip :: proc(ctx:^ui.Context,w,h:i32) {
    panel_tooltip(ctx,w,h,{PROJECT_AUTHORING_DISABLED_LINE_1,PROJECT_AUTHORING_DISABLED_LINE_2})
}

panel_tooltip :: proc(ctx:^ui.Context,w,h:i32,lines:[]string) {
    padding :: i32(8)
    width:=i32(0)
    for line in lines { width=max(width,ctx.text_width(ctx.style.font,line)) }
    width=min(w,width+2*padding)
    pitch:=ctx.text_height(ctx.style.font)+3
    height:=2*padding+i32(len(lines))*pitch
    x:=clamp(ctx.mouse_pos.x+12,0,max(0,w-width))
    y:=ctx.mouse_pos.y+20
    if y+height>h { y=max(0,ctx.mouse_pos.y-height-8) }
    box:=ui.Rect{x,y,width,height}
    ui.push_clip_rect(ctx,{0,0,w,h})
    defer ui.pop_clip_rect(ctx)
    ui.draw_rect(ctx,box,ctx.style.colors[.PANEL_BG])
    ui.draw_box(ctx,box,ctx.style.colors[.BORDER])
    for line,index in lines {
        at:=ui.Vec2{x+padding,y+padding+i32(index)*pitch}
        ui.draw_text(ctx,ctx.style.font,line,at,ctx.style.colors[.TEXT])
    }
}

begin_command_list :: proc(ctx:^ui.Context,name:string,rect:ui.Rect,items_count:int,row_height:i32,selected:int,reset:bool,w,h:i32) {
    cnt:=ui.get_container(ctx,name); cnt.rect=rect; cnt.open=true
    height:=i32(items_count)*row_height
    width:=rect.w-2*MENU_PADDING
    if height+2*MENU_PADDING>rect.h { width-=ctx.style.scrollbar_size }
    cnt.content_size={max(0,width),height}
    if reset { cnt.scroll={} }
    if selected>=0 {
        offset:=i32(selected)*row_height
        visible:=max(row_height,rect.h-2*MENU_PADDING)
        cnt.scroll.y=clamp(cnt.scroll.y,max(0,offset+row_height-visible),offset)
    }
    ui.push_clip_rect(ctx,{0,0,w,h})
    ui.draw_rect(ctx,{rect.x+3,rect.y+4,rect.w,rect.h},{4,9,12,115})
    ui.draw_box(ctx,{rect.x-1,rect.y-1,rect.w+2,rect.h+2},ctx.style.colors[.BORDER])
    ui.pop_clip_rect(ctx)
    _=ui.begin_window(ctx,name,rect,{.NO_TITLE,.NO_CLOSE,.NO_RESIZE})
}

RECENT_ROW_HEIGHT :: 46
recent_menu_rect :: proc(parent:ui.Rect,y,w,h:i32,count:int) -> ui.Rect {
    width:=min(420,max(1,w-8))
    x:=parent.x+parent.w
    if x+width>w-4 {
        if parent.x-4>=width { x=parent.x-width }
        else if w-x-4>=230 { width=w-x-4 }
        else { x=max(0,w-width-4) }
    }
    height:=min(2*MENU_PADDING+i32(count)*RECENT_ROW_HEIGHT,max(1,h-8))
    return {x,clamp(y-MENU_PADDING,0,max(0,h-height-4)),width,height}
}

recent_path_label :: proc(ctx:^ui.Context,path:string,width:i32) -> string {
    if ctx.text_width(ctx.style.font,path)<=width { return path }
    for ch,index in path {
        if ch!='/' && ch!='\\' { continue }
        suffix:=fmt.tprintf("…%s",path[index:])
        if ctx.text_width(ctx.style.font,suffix)<=width { return suffix }
    }
    return fit_text(filepath.base(path),f32(width),ui_font_size(ctx.style.font))
}

recent_menu_ui :: proc(a:^Editor,rect:ui.Rect,fresh,enter:bool,w,h:i32) {
    ctx:=&a.ui; m:=&a.main_menu
    chosen:= -1
    begin_command_list(ctx,"Recent locations",rect,len(a.recent_projects),RECENT_ROW_HEIGHT,
                       m.recent_selected if m.keyboard else -1,fresh,w,h)
    for item,i in a.recent_projects {
        row(ctx,RECENT_ROW_HEIGHT); r:=ui.layout_next(ctx); id:=ui.get_id(ctx,i)
        hovered:=ui.hot(ctx,r)
        if hovered && !m.keyboard { m.recent_selected=i }
        if !fresh {
            if ui.pressed_over(ctx,r) { ctx.active=id }
            if ctx.active==id && ui.released_over(ctx,r) || m.keyboard && m.recent_selected==i && enter { chosen=i }
        }
        if m.keyboard && m.recent_selected==i || !m.keyboard && hovered { ui.draw_rect(ctx,r,ctx.style.colors[.BUTTON_HOVER]) }
        name:=filepath.base(item.root); if name=="" { name=item.root }
        kind:="Source" if item.explore_only else "Project"
        // This frame is presented before the editor saves and switches.
        if chosen==i { name=fmt.tprintf("Opening %s…",name) }
        path_rect:=ui.Rect{r.x+8,r.y+22,max(0,r.w-16),22}
        kind_width:=ctx.text_width(ctx.style.font,kind)+2*ctx.style.padding
        name_width:=max(0,path_rect.w-kind_width)
        ui.draw_control_text(ctx,fit_text(name,f32(max(0,name_width-2*ctx.style.padding)),ui_font_size(ctx.style.font)),{path_rect.x,r.y,name_width,24},.TEXT)
        ui.draw_control_text(ctx,kind,{path_rect.x+name_width,r.y,kind_width,24},.SECONDARY_TEXT)
        ui.draw_control_text(ctx,recent_path_label(ctx,item.root,path_rect.w-2*ctx.style.padding),path_rect,.SECONDARY_TEXT)
    }
    ui.end_window(ctx)
    if chosen>=0 { a.pending_recent=a.recent_projects[chosen]; close_popup(a) }
}

keyboard_help_ui :: proc(ctx:^ui.Context) {
    for item in ([?][2]string{
        {"F10","Open or close the menu bar"}, {"← / →","Switch menus"}, {"↑ / ↓","Highlight a command"},
        {"Enter","Choose the highlighted command"}, {"Esc","Dismiss the menu or dialog"},
        {"Ctrl+O","Open a project or source folder"}, {"Ctrl+S","Save project or exploration layout"},
        {"Ctrl+Z / Ctrl+Y","Undo / redo"}, {"F5","Build and run the project"},
        {"Home / .","Fit the graph / selected node"}, {"N","Toggle the graph sidebar"},
        {"Tab","Return to the parent in Visual Code"}, {"F3","Find a node to add to an editable graph"},
        {"Ctrl+F","Find text in Source"}, {"F3 / Shift+F3","Next / previous match in Source"},
        {"Enter / Shift+Enter","Next / previous match in the Find field"}, {"Esc","Close Find in Source"},
    }) {
        ui.layout_row(ctx,[]i32{126,-1},26); ui.caption(ctx,item[0]); ui.label(ctx,item[1])
    }
}
