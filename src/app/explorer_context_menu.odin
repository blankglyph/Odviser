package main

import "core:path/filepath"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

Explorer_Menu_Action :: enum { Create, Analysis, OpenTab, Documentation }
Explorer_Menu_Item :: struct {
    kind:e.Source_Item,
    label:string,
    separator:bool,
    action:Explorer_Menu_Action,
    shortcut:string,
    enabled:bool,
}
explorer_directory_menu_items := [?]Explorer_Menu_Item{
    {kind=.File,label="New file..."},
    {kind=.Directory,label="New directory..."},
}
explorer_file_menu_items := [?]Explorer_Menu_Item{
    {kind=.Import,label="Add import..."},
    {kind=.Procedure,label="Add procedure..."},
    {kind=.Struct,label="Add struct...",separator=true},
    {kind=.Enum,label="Add enum..."},
    {kind=.Union,label="Add union..."},
    {kind=.Alias,label="Add type alias..."},
    {kind=.Constant,label="Add constant...",separator=true},
    {kind=.Global,label="Add global variable..."},
    {kind=.ForeignImport,label="Add foreign import...",separator=true},
    {kind=.Declaration,label="Add Odin declaration..."},
}
MENU_ROW_HEIGHT :: 28
MENU_PADDING :: 6
MENU_LABEL_PADDING :: 8
EXPLORER_MENU_SEPARATOR :: 8
EXPLORER_OPEN_TAB_LABEL :: "Open in New Tab"
EXPLORER_OPEN_TAB_SHORTCUT :: "Ctrl+Click"

menu_draw_row :: proc(ctx:^ui.Context,r:ui.Rect,label,shortcut:string,enabled,highlighted:bool) {
    if highlighted { ui.draw_rect(ctx,r,ctx.style.colors[.BUTTON_HOVER]) }
    content:=ui.Rect{r.x+MENU_LABEL_PADDING,r.y,max(0,r.w-2*MENU_LABEL_PADDING),r.h}
    if shortcut!="" {
        width:=ctx.text_width(ctx.style.font,shortcut)+2*ctx.style.padding
        if content.w>width+ctx.text_width(ctx.style.font,label)+2*ctx.style.padding {
            hint:=ui.Rect{content.x+content.w-width,r.y,width,r.h}
            ui.draw_control_text(ctx,shortcut,hint,.SECONDARY_TEXT if enabled else .DISABLED_TEXT)
            content.w-=width
        }
    }
    text:=fit_text(label,f32(max(0,content.w-2*ctx.style.padding)),ui_font_size(ctx.style.font))
    ui.draw_control_text(ctx,text,content,.TEXT if enabled else .DISABLED_TEXT)
}

explorer_menu_content_height :: proc(items:[]Explorer_Menu_Item) -> i32 {
    height:i32=MENU_PADDING*2
    for item in items { height+=MENU_ROW_HEIGHT; if item.separator { height+=EXPLORER_MENU_SEPARATOR } }
    return height
}

explorer_menu_items :: proc(a:^Editor,read_only:bool) -> []Explorer_Menu_Item {
    base:=explorer_directory_menu_items[:] if a.explorer_context_kind==.Directory else explorer_file_menu_items[:]
    if a.explorer_context_kind==.File && !strings.has_suffix(a.explorer_context_path,".odin") { base=nil }
    items:=make([dynamic]Explorer_Menu_Item,0,len(base)+3,context.temp_allocator)
    target:=a.explorer_context_selection
    if target.kind==.Declaration || target.kind==.Container && target.container_kind==.File {
        append(&items,{label=EXPLORER_OPEN_TAB_LABEL,action=.OpenTab,shortcut=EXPLORER_OPEN_TAB_SHORTCUT,
            enabled=target.kind!=.Declaration || view_selection_entry(a,target)!=nil})
    }
    if !cleanup_tab_active(a) && state_page(a)==nil {
        if target.kind==.Declaration {
            symbol:=entry_documentation_target(a,view_selection_entry(a,target))
            append(&items,{label=documentation_action(a,symbol),action=.Documentation,enabled=symbol.key!="" && !a.protected_project})
        } else if target.source.file!="" && target.name!="" {
            _,found:=foreign_tree_destination(a,target)
            append(&items,{label="Document symbol",action=.Documentation,enabled=found && !a.protected_project})
        }
    }
    if a.explorer_context_kind==.File && e.markdown_path(a.explorer_context_path) { return items[:] }
    why:=explorer_context_exclusion(a)
    label:="Exclude from analysis"
    switch why {
    case .None:
    case .Path: label="Include in analysis"
    case .Parent: label="Excluded by parent directory"
    case .Tests: label="Excluded by test-file setting"
    }
    scope:=Explorer_Menu_Item{
        label=label,action=.Analysis,
        enabled=(a.catalog!=nil || a.index_job!=nil) && !a.protected_project && why!=.Tests && why!=.Parent,
    }
    if read_only { append(&items,scope) }
    for item,index in base {
        item:=item
        item.enabled=!read_only
        if index==0 && len(items)>0 { item.separator=true }
        append(&items,item)
    }
    if !read_only {
        scope.separator=true
        append(&items,scope)
    }
    return items[:]
}

// Navigate across the enabled rows even when disabled commands separate them.
explorer_menu_move :: proc(items:[]Explorer_Menu_Item,index,direction:int) -> int {
    index:=index
    if index<0 && direction<0 { index=0 }
    for _ in items {
        index=(index+direction+len(items))%len(items)
        if items[index].enabled { return index }
    }
    return -1
}

explorer_context_exclusion :: proc(a:^Editor) -> e.Exclusion_Reason {
    return editor_source_exclusion(a,a.explorer_context_path,a.explorer_context_kind==.Directory)
}

explorer_menu_error :: proc(a:^Editor) -> string {
    if err:=explorer_write_error(a,a.explorer_context_path); err!="" { return err }
    if filepath.base(a.explorer_context_path)=="odviser_generated.odin" { return "This file is generated. Create an ordinary Odin file to add declarations." }
    return ""
}

// Prefer the lower-right of the current pointer; flip at the window edges.
// The rectangle is recomputed on every opening, independent of old UI state.
explorer_menu_rect :: proc(a:^Editor,w,h:f32,items:[]Explorer_Menu_Item) -> ui.Rect {
    ctx:=&a.ui; width:i32=180
    height:=explorer_menu_content_height(items)
    for item in items {
        size:=ctx.text_width(ctx.style.font,item.label)+36
        if item.shortcut!="" { size+=ctx.text_width(ctx.style.font,item.shortcut)+20 }
        width=max(width,size)
    }
    if height>i32(h)-8 { width+=ctx.style.scrollbar_size }
    return pointer_menu_rect(a.explorer_menu_position,i32(w),i32(h),width,height)
}

pointer_menu_rect :: proc(pointer:e.Vec2,window_width,window_height,width,height:i32) -> ui.Rect {
    width:=min(width,max(1,window_width-8)); height:=min(height,max(1,window_height-8))
    x,y:=i32(pointer.x)+2,i32(pointer.y)+2
    if x+width>window_width-4 { x=i32(pointer.x)-width-2 }
    if y+height>window_height-4 { y=i32(pointer.y)-height-2 }
    limit_x,limit_y:=max(0,window_width-width),max(0,window_height-height)
    margin_x,margin_y:=min(4,limit_x/2),min(4,limit_y/2)
    return {clamp(x,margin_x,limit_x-margin_x),clamp(y,margin_y,limit_y-margin_y),width,height}
}

Pointer_Action_Menu :: struct {
    position:e.Vec2,
    opened:ui.Frame_Index,
    pressed,selected:int,
}

open_pointer_action_menu :: proc(a:^Editor,menu:^Pointer_Action_Menu,popup:Popup,mouse:gfx.Vector2) {
    menu^={position=e.Vec2(mouse),opened=a.ui.frame}
    ui.set_focus(&a.ui,0)
    a.popup=popup
    ui.open_popup(&a.ui,popup_title(popup))
}

pointer_action_menu :: proc(a:^Editor,menu:^Pointer_Action_Menu,w,h:i32,label:string,enabled:bool) -> bool {
    return pointer_action_list(a,menu,w,h,{{label,enabled}})==1
}

Pointer_Action :: struct { label:string, enabled:bool }

// One-based item indices keep a click tied to the row where it began.
pointer_action_list :: proc(a:^Editor,menu:^Pointer_Action_Menu,w,h:i32,items:[]Pointer_Action) -> int {
    ctx:=&a.ui
    width:=i32(0)
    for item in items { width=max(width,ctx.text_width(ctx.style.font,item.label)+4*MENU_PADDING+2*MENU_LABEL_PADDING) }
    rect:=pointer_menu_rect(menu.position,w,h,width,i32(len(items))*MENU_ROW_HEIGHT+2*MENU_PADDING)
    outside_click:=!ui.contains(rect,ctx.mouse_pos) && (gfx.mouse_pressed(.LEFT) || gfx.mouse_pressed(.MIDDLE))
    if !gfx.focused() || menu.opened!=ctx.frame && (gfx.mouse_pressed(.RIGHT) || outside_click) {
        close_popup(a)
        return 0
    }
    padding:=ctx.style.padding
    ctx.style.padding=MENU_PADDING
    defer { ctx.style.padding=padding }
    if !ui.begin_window(ctx,popup_title(a.popup),rect,{.NO_TITLE,.NO_CLOSE,.NO_RESIZE,.NO_SCROLL}) { return 0 }
    defer ui.end_window(ctx)
    ui.draw_box(ctx,rect,ctx.style.colors[.BORDER])
    if gfx.key_pressed(.DOWN) || gfx.key_pressed(.UP) {
        step:=1 if gfx.key_pressed(.DOWN) else -1
        next:=menu.selected-1
        if next<0 && step<0 { next=0 }
        for _ in 0..<len(items) {
            next=(next+step+len(items))%len(items)
            if items[next].enabled { menu.selected=next+1; ui.set_focus(ctx,ui.get_id(ctx,items[next].label)); break }
        }
    }
    chosen:=0
    for action,i in items {
        item:=ui.Rect{rect.x+MENU_PADDING,rect.y+MENU_PADDING+i32(i)*MENU_ROW_HEIGHT,max(1,rect.w-2*MENU_PADDING),MENU_ROW_HEIGHT}
        id:=ui.get_id(ctx,action.label)
        if action.enabled {
            ui.register_focus(ctx,id,item)
            if ui.pressed_over(ctx,item) { menu.pressed=i+1 }
            enter:=(gfx.key_pressed(.RETURN) || gfx.key_pressed(.KP_ENTER)) && (ctx.focus_id==id || ctx.focus_id==0 && i==0)
            if menu.pressed==i+1 && ui.released_over(ctx,item) || enter { chosen=i+1 }
        }
        menu_draw_row(ctx,item,action.label,"",action.enabled,action.enabled && (ui.hot(ctx,item) || ctx.focus_id==id))
    }
    if gfx.mouse_released(.LEFT) { menu.pressed=0 }
    if chosen>0 { close_popup(a) }
    return chosen
}

explorer_open_context_menu :: proc(a:^Editor,path:string,kind:Catalog_Tree_Kind,mouse:gfx.Vector2,selection:View_Selection={}) {
    a.explorer_context_path=strings.clone(path); a.explorer_context_kind=kind
    a.explorer_context_selection=own_view_selection(a,selection)
    a.explorer_menu_position={mouse.x,mouse.y}; a.explorer_menu_open_frame=a.ui.frame
    a.explorer_menu_selected= -1; a.explorer_menu_pressed= -1; a.explorer_menu_keyboard=false
    a.catalog_click_key=""
    ui.set_focus(&a.ui,0)
    ui.open_popup(&a.ui,popup_title(.ExplorerMenu))
    cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
    items:=explorer_menu_items(a,explorer_menu_error(a)!="")
    cnt.rect=explorer_menu_rect(a,f32(gfx.window_width()),f32(gfx.window_height()),items); cnt.scroll={}
    a.popup=.ExplorerMenu
}

// A dismissing click belongs to the menu, not to a control behind it. Capture
// input before any underlying panel runs, including when the pointer moved
// and clicked outside the menu in the very same frame.
explorer_context_menu_capture_input :: proc(a:^Editor) {
    if a.popup!=.ExplorerMenu { return }
    ctx:=&a.ui
    ctx.hover_root=ui.get_container(ctx,popup_title(.ExplorerMenu))
    ctx.mouse_pressed_bits={}; ctx.mouse_released_bits={}
}

explorer_context_menu_ui :: proc(a:^Editor,w,h:f32) {
    ctx:=&a.ui
    items:=explorer_menu_items(a,explorer_menu_error(a)!="")
    rect:=explorer_menu_rect(a,w,h,items); mouse:=gfx.mouse_position()
    inside:=gfx.contains(mouse,{f32(rect.x),f32(rect.y),f32(rect.w),f32(rect.h)})
    if a.explorer_menu_open_frame!=ctx.frame && (!gfx.focused() || gfx.mouse_pressed(.RIGHT) || !inside && (gfx.mouse_pressed(.LEFT) || gfx.mouse_pressed(.MIDDLE))) {
        close_popup(a); return
    }
    if ctx.mouse_delta.x!=0 || ctx.mouse_delta.y!=0 { a.explorer_menu_keyboard=false }
    selected:=a.explorer_menu_selected
    if gfx.key_pressed(.DOWN) { a.explorer_menu_selected=explorer_menu_move(items,selected,1); a.explorer_menu_keyboard=true }
    if gfx.key_pressed(.UP) { a.explorer_menu_selected=explorer_menu_move(items,selected,-1); a.explorer_menu_keyboard=true }
    if gfx.key_pressed(.HOME) { a.explorer_menu_selected=explorer_menu_move(items,-1,1); a.explorer_menu_keyboard=true }
    if gfx.key_pressed(.END) { a.explorer_menu_selected=explorer_menu_move(items,-1,-1); a.explorer_menu_keyboard=true }
    padding,spacing:=ctx.style.padding,ctx.style.spacing
    ctx.style.padding=MENU_PADDING; ctx.style.spacing=0
    defer { ctx.style.padding=padding; ctx.style.spacing=spacing }
    cnt:=ui.get_container(ctx,popup_title(.ExplorerMenu)); cnt.rect=rect; cnt.open=true
    height:=explorer_menu_content_height(items)
    width:=rect.w; if height>rect.h { width-=ctx.style.scrollbar_size }
    cnt.body=rect
    cnt.content_size={max(0,width-MENU_PADDING*2),height-MENU_PADDING*2}
    if a.explorer_menu_keyboard && a.explorer_menu_selected>=0 {
        offset:i32
        for item,index in items {
            if item.separator { offset+=EXPLORER_MENU_SEPARATOR }
            if index==a.explorer_menu_selected { break }
            offset+=MENU_ROW_HEIGHT
        }
        visible:=max(1,rect.h-MENU_PADDING*2)
        if offset<cnt.scroll.y { cnt.scroll.y=offset }
        if offset+MENU_ROW_HEIGHT>cnt.scroll.y+visible { cnt.scroll.y=offset+MENU_ROW_HEIGHT-visible }
    }
    // Underlying panels have already run with mouse input captured. Restore
    // it only for this root so its scrollbar can receive and drag the thumb.
    if inside && gfx.mouse_pressed(.LEFT) { ctx.mouse_pressed_bits+={.LEFT} }
    if gfx.mouse_released(.LEFT) { ctx.mouse_released_bits+={.LEFT} }
    if !ui.begin_window(ctx,popup_title(.ExplorerMenu),rect,{.NO_TITLE,.NO_CLOSE,.NO_RESIZE}) { return }
    defer ui.end_window(ctx)
    // Vertical scrolling remains available in a short window. Rows always fit
    // the menu width and never create a horizontal scrollbar.
    chosen:= -1
    for item,index in items {
        enabled:=item.enabled
        if item.separator {
            row(ctx,EXPLORER_MENU_SEPARATOR); separator:=ui.layout_next(ctx)
            ui.draw_rect(ctx,{separator.x+4,separator.y+EXPLORER_MENU_SEPARATOR/2,max(0,separator.w-8),1},ctx.style.colors[.BORDER])
        }
        row(ctx,MENU_ROW_HEIGHT); r:=ui.layout_next(ctx)
        hovered:=inside && gfx.contains(mouse,{f32(r.x),f32(r.y),f32(r.w),f32(r.h)}) && gfx.contains(mouse,{f32(cnt.body.x),f32(cnt.body.y),f32(cnt.body.w),f32(cnt.body.h)})
        if enabled && hovered && !a.explorer_menu_keyboard { a.explorer_menu_selected=index }
        active:=enabled && (a.explorer_menu_keyboard && a.explorer_menu_selected==index || !a.explorer_menu_keyboard && hovered)
        menu_draw_row(ctx,r,item.label,item.shortcut,enabled,active)
        if enabled && hovered && gfx.mouse_pressed(.LEFT) { a.explorer_menu_pressed=index }
        if enabled && hovered && gfx.mouse_released(.LEFT) && a.explorer_menu_pressed==index { chosen=index }
    }
    if gfx.mouse_released(.LEFT) { a.explorer_menu_pressed= -1 }
    selected=a.explorer_menu_selected
    if selected>=0 && selected<len(items) && items[selected].enabled && (gfx.key_pressed(.RETURN) || gfx.key_pressed(.KP_ENTER)) {
        chosen=selected
    }
    if chosen<0 { return }
    switch items[chosen].action {
    case .Documentation:
        close_popup(a)
        target:=a.explorer_context_selection
        if entry:=view_selection_entry(a,target); entry!=nil {
            _=apply_declaration_selection_mode(a,entry,source_only=true)
        } else if d,ok:=foreign_tree_destination(a,target); ok {
            source_follow_definition(a,d)
            if a.source_location!=d.source { return }
        } else { return }
        show_documentation(a)
    case .OpenTab:
        close_popup(a)
        request_explorer_tab(a,a.explorer_context_selection)
    case .Analysis:
        close_popup(a)
        set_analysis_exclusion(a,a.explorer_context_path,explorer_context_exclusion(a)!=.Path)
    case .Create:
        cnt.open=false
        explorer_begin_create(a,items[chosen].kind)
    }
}
