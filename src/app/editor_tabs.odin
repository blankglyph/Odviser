package main

import "base:runtime"
import "core:fmt"
import "core:path/filepath"
import "core:reflect"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

EDITOR_TAB_BAR_HEIGHT :: 44
EDITOR_TAB_REVEAL_LABEL :: "Reveal in Source Explorer"
Editor_Tab_Symbol :: union { e.Catalog_Kind, Catalog_Tree_Kind, ui.Icon }

Editor_Tab_Content :: struct {
    active_graph:e.Id,
    relation_overview:bool,
    view_mode:View_Mode,
    preferred_view_mode:View_Mode,
    visual_code_selection_unavailable:bool,
    mode_views:[3]Mode_View,
    view_selection,view_selection_projection:View_Selection,
    visual_code_root_key:string,
    visual_code_root_source:e.Source_Location,
    type_view:Type_View_State,
    import_view:Import_View_State,
    relation_kind:e.Relation_Kind,
    relation_focus:string,
    relation_depth:int,
    relationship_filters:Maybe(e.Relationship_Filter),
    group_by_file:bool,
    call_query:Call_Query,
    call_site:e.Id,
    explorer_selected_path:string,
    explorer_selected_kind:Catalog_Tree_Kind,
    entry_key,body_entry_key:string,
    body_source:e.Source_Location,
    catalog_selected_index:int,
    source_tab:int,
    source_scroll:int, // Requested first line of the bottom pane, or -1 after applying it.
    navigation:[dynamic]Nav_Location,
    source_location:e.Source_Location,
    source_text:string,
    using source_document:Source_Document,
    source_document_buffer,source_text_buffer:^Source_Buffer,
    source_history:Source_History,
    source_view_selection:View_Selection,
    source_view_measured:bool,
    source_view_scale:f32,
    source_view_width:i32,
    source_view_reset_scroll:bool,
    source_view_start_line:int,
    source_view_reveal_offset:int,
    source_view_target_line:int,
    definition_links_enabled:bool,
    source_side_tab:Source_Side_Tab,
    source_outline:Source_Outline,
    source_find:Source_Find,
}

Tab_Action :: enum { None, New, Select, Close, RevealInExplorer, Explorer, Definition, Packages, Overview, MemoryOverview, MemorySite }
Tab_Request :: struct {
    kind:Tab_Action,
    index:int,
    explorer_selection:View_Selection,
    definition:Source_Definition,
    path:Memory_Graph_Path,
    memory_destination:Maybe(Memory_Investigation_View),
    invalidation_event:int, // one-based selection to apply after restoring the overview tab
}

Editor_Tab :: struct {
    content:Editor_Tab_Content,
    location:Nav_Location,
    workspace_tab:^Workspace_Tab_State,
    has_graph,reindexed,has_source_selection:bool,
    title:string,
    symbol:Editor_Tab_Symbol,
    map_kind:Tab_Action,
    path:Memory_Graph_Path, path_node:e.Id,
    source_scroll,outline_scroll:ui.Vec2,
}
Editor_Tabs :: struct {
    items:[dynamic]^Editor_Tab,
    active,first,visible:int,
    reveal:bool,
    request:Tab_Request,
    menu_index:int,
    menu_open_frame:ui.Frame_Index,
    menu_position:e.Vec2,
    menu_pressed:bool,
}

ensure_editor_tab :: proc(a:^Editor) {
    if len(a.tabs.items)>0 { return }
    heap:=runtime.heap_allocator()
    a.tabs.items=make([dynamic]^Editor_Tab,allocator=heap)
    append(&a.tabs.items,new(Editor_Tab,heap))
}

// The active tab's content lives in Editor. Inactive tabs own their source
// buffers and histories, and keep only an identity and camera for the graph.
// Authored graphs and their edits always belong to the shared project.
free_editor_tab :: proc(tab:^Editor_Tab) {
    page:=&tab.content
    source_history_clear(&page.source_history); delete(page.source_history.entries)
    source_buffer_release(&page.source_document_buffer); source_buffer_release(&page.source_text_buffer)
    destroy_source_outline(&page.source_outline)
    delete(page.source_find.matches)
    delete(tab.location.selection)
    delete(tab.title,runtime.heap_allocator())
    free(tab,runtime.heap_allocator())
}

clear_editor_tabs :: proc(a:^Editor) {
    clear_cleanup_review(&a.cleanup_review)
    delete(a.source_find.matches); a.source_find={}
    for tab in a.tabs.items { free_editor_tab(tab) }
    delete(a.tabs.items)
    a.tabs={}
}

editor_tab_caption :: proc(a:^Editor) -> (string,Editor_Tab_Symbol) {
    if cleanup_tab_active(a) { return "Memory overview",ui.Icon.MEMORY }
    if a.view_mode==.Source {
        content:=&a.source_view_content
        if a.source_outline.selected>0 && a.source_outline.selected<=len(a.source_outline.symbols) && a.source_view_target_line>0 {
            symbol:=&a.source_outline.symbols[a.source_outline.selected-1]
            return symbol.name,symbol.catalog_kind
        }
        if content.title!="" {
            if kind,ok:=content.declaration_kind.?; ok { return content.title,kind }
            return content.title,Catalog_Tree_Kind.File
        }
        if a.explorer_selected_path!="" { return filepath.base(a.explorer_selected_path),a.explorer_selected_kind }
    } else if g:=current_graph(a); g!=nil {
        if relation_view(a) {
            if a.relation_focus=="" {
                if a.relation_overview { return "Project overview",ui.Icon.BRAND }
                return "Project packages",Catalog_Tree_Kind.Directory
            }
            // The first card describes the focus even when a neighbor is selected.
            if len(g.nodes)>0 {
                focus:=&g.nodes[0]
                if kind,ok:=reflect.enum_from_name(e.Catalog_Kind,focus.type_name); ok { return focus.name,kind }
                return focus.name,ui.Icon.BRAND
            }
        }
        if len(g.nodes)>0 {
            if type_root_view(a) { return g.nodes[0].name,e.Catalog_Kind.Type }
            if import_root_view(a) { return g.nodes[0].name,e.Catalog_Kind.Import }
            if procedure_root_view(a) { return g.nodes[0].name,e.Catalog_Kind.Procedure }
        }
        if a.tabs.active>=0 && a.tabs.active<len(a.tabs.items) {
            link:=a.tabs.items[a.tabs.active].path
            if memory_path_current(a,link) { return fmt.tprintf("%s · %s",g.name,link.site.label),e.Catalog_Kind.Procedure }
        }
        return g.name,e.Catalog_Kind.Procedure
    }
    return "New tab",Catalog_Tree_Kind.File
}

draw_editor_tab_symbol :: proc(ctx:^ui.Context,symbol:Editor_Tab_Symbol,r:ui.Rect) {
    switch kind in symbol {
    case Catalog_Tree_Kind: catalog_tree_icon(ctx,kind,r)
    case e.Catalog_Kind:
        glyph:=catalog_symbol_icon(kind)
        ui.draw_icon(ctx,glyph.icon,r,glyph.color)
    case ui.Icon: ui.draw_icon(ctx,kind,r,ctx.style.colors[.ACCENT])
    }
}

park_editor_tab :: proc(a:^Editor) {
    tab:=a.tabs.items[a.tabs.active]
    memory_restore_bookmark(a,tab.path)
    cancel_canvas_gesture(a)
    own_status(a)
    title,symbol:=editor_tab_caption(a)
    tab.title=strings.clone(title,runtime.heap_allocator()); tab.symbol=symbol
    tab.has_source_selection=editor_tab_has_source_selection(a)
    if g:=current_graph(a); g!=nil {
        tab.location=capture_navigation(a,g,tab_bookmark=true)
        tab.has_graph=true
        store_view(a)
    }
    tab.source_scroll=ui.get_container(&a.ui,"Source view").scroll
    tab.outline_scroll=source_outline_container(a).scroll
    tab.content=a.tab_content; a.tab_content={}
    a.viewing=false; a.view={}; a.relationship_files={}; a.view_key=""; a.scope=0; a.selected=0; a.inspect_id=0
    clear(&a.selection)
    a.node_input_edit={}; a.node_name_edit={}; a.node_type_edit={}; a.node_string_edit={}
    a.source_links.ready=false; a.source_links.hovered=false
    a.catalog_click_key=""; a.ui.active=0; a.ui.autoscroll={}; a.ui.scrollbar={}
    ui.set_focus(&a.ui,0)
    canvas_cache_invalidate(a); memory_forget(&a.memory_view)
}

// Re-resolve suspended documents after source edits or a manual refresh.
invalidate_tab_catalogs :: proc(a:^Editor) {
    clear_cleanup_review(&a.cleanup_review)
    for tab,index in a.tabs.items {
        if index==a.tabs.active { continue }
        tab.reindexed=true
        tab.location.call_site={}
        tab.content.mode_views={}
        clear(&tab.content.navigation)
        source_history_clear(&tab.content.source_history)
    }
}

refresh_tab_source :: proc(a:^Editor) {
    page:=&a.tab_content
    file:=page.source_view_content.file
    if !page.source_view_content.available || file=="" { return }
    target:=page.source_view_target_line
    selection:=page.source_view_selection
    if !page.source_view_content.whole_file {
        entry:=view_selection_entry(a,selection)
        if entry==nil && a.catalog!=nil && selection.entry_key!="" {
            for &candidate in a.catalog.entries {
                if candidate.key==selection.entry_key && candidate.source.file==file {
                    if entry!=nil { entry=nil; break }
                    entry=&candidate
                }
            }
        }
        if entry!=nil {
            _=begin_catalog_selection(a,.Source,entry,true)
            page.source_view_selection=own_view_selection(a,declaration_view_selection(entry))
            set_source_view_content(a,source_content_for_entry(entry))
            page.source_view_reset_scroll=false
            return
        }
    }
    select_catalog_container(a,.File,file)
    page.source_view_target_line=clamp(target,0,page.source_view_content.last_line)
    page.source_view_reset_scroll=false
}

activate_editor_tab :: proc(a:^Editor,index:int) {
    tab:=a.tabs.items[index]
    a.tabs.active=index; a.tabs.reveal=true
    a.catalog_reveal_workspace=true
    a.tab_content=tab.content; tab.content={}
    if tab.workspace_tab!=nil {
        restore_workspace_tab(a,tab.workspace_tab)
        tab.workspace_tab=nil
    } else if tab.has_graph {
        // Reconstruct from the current catalog/project. A tab never replays
        // saved node positions over edits made in another tab.
        selection,projection:=a.view_selection,a.view_selection_projection
        source,line,pane:=a.source_location,a.source_scroll,a.source_tab
        tab.location.options=projection_options(a)
        if !restore_navigation(a,tab.location) {
            path:=tab.location.body_source.file
            if path=="" { path=tab.location.visual_code_root_source.file }
            if path!="" { select_catalog_container(a,.File,path) }
            else { a.view_mode=.Source; set_source_view_content(a,{}) }
            a.status="This graph is no longer available."
        } else {
            a.view_selection,a.view_selection_projection=selection,projection
            a.source_location,a.source_scroll,a.source_tab=source,line,pane
        }
    }
    if tab.reindexed && a.view_mode==.Source { refresh_tab_source(a) }
    tab.reindexed=false
    ui.get_container(&a.ui,"Source view").scroll=tab.source_scroll
    source_outline_container(a).scroll=tab.outline_scroll
    delete(tab.location.selection); tab.location={}; tab.has_graph=false
    delete(tab.title,runtime.heap_allocator()); tab.title=""
    if tab.map_kind==.MemoryOverview { a.status="See where memory comes from and how it is retired, then review allocators, owners and warnings." }
}

new_editor_tab :: proc(a:^Editor) {
    preferred,links_enabled,side,depth:=a.preferred_view_mode,a.definition_links_enabled,a.source_side_tab,a.relation_depth
    group_by_file:=a.group_by_file
    park_editor_tab(a)
    tab:=new(Editor_Tab,runtime.heap_allocator())
    tab.content.view_mode=.Source; tab.content.preferred_view_mode=preferred
    tab.content.group_by_file=group_by_file
    tab.content.definition_links_enabled=links_enabled
    tab.content.source_side_tab=side; tab.content.relation_depth=max(1,depth)
    tab.content.visual_code_selection_unavailable=true; tab.content.catalog_selected_index= -1
    append(&a.tabs.items,tab)
    activate_editor_tab(a,len(a.tabs.items)-1)
}

switch_editor_tab :: proc(a:^Editor,index:int) {
    if index==a.tabs.active || index<0 || index>=len(a.tabs.items) { return }
    park_editor_tab(a); activate_editor_tab(a,index)
}

close_editor_tab :: proc(a:^Editor,index:int) {
    if index<0 || index>=len(a.tabs.items) { return }
    active:=index==a.tabs.active
    if active {
        if len(a.tabs.items)==1 { new_editor_tab(a); active=false }
        else { park_editor_tab(a) }
    }
    // Graph paths borrow the overview index even if its own tab is closed.
    if a.tabs.items[index].map_kind==.MemoryOverview {
        a.workspace_memory_to_restore=nil
        in_use:=a.cleanup_review.tracking.overlay!=nil
        for tab in a.tabs.items { if memory_path_current(a,tab.path) { in_use=true; break } }
        if !in_use { dismiss_cleanup_review(&a.cleanup_review) }
    }
    free_editor_tab(a.tabs.items[index]); ordered_remove(&a.tabs.items,index)
    if active { activate_editor_tab(a,min(index,len(a.tabs.items)-1)) }
    else if index<a.tabs.active { a.tabs.active-=1 }
    a.tabs.reveal=true
}

project_map_tab :: proc(a:^Editor,kind:Tab_Action) {
    if a.catalog==nil { return }
    selection:=own_view_selection(a,current_view_selection(a))
    entry:=selected_catalog_entry(a)
    if a.view_mode!=.Relationships { entry=view_selection_entry(a,selection) }
    if selection.kind==.Container { entry=nil }
    target:= -1
    for tab,i in a.tabs.items { if tab.map_kind==kind { target=i; break } }
    if target<0 {
        new_editor_tab(a)
        a.tabs.items[a.tabs.active].map_kind=kind
    } else { switch_editor_tab(a,target) }
    overview:=kind==.Overview
    if !relation_view(a) || a.relation_focus!="" || a.relation_overview!=overview || !overview && a.relation_kind!=.Import {
        open_project_relationships(a,overview,selection,entry)
    } else {
        _=begin_catalog_selection(a,.Relationships,entry,true)
        if entry!=nil { retain_view_selection(a,selection) }
    }
}

request_explorer_tab :: proc(a:^Editor,selection:View_Selection) {
    if selection.kind==.None { return }
    a.tabs.request={kind=.Explorer,explorer_selection=own_view_selection(a,selection)}
}

// Dispatch only after UI windows close, so scroll-container IDs are resolved
// at the root and no renderer is still traversing the outgoing projection.
service_editor_tab_request :: proc(a:^Editor) {
    request:=a.tabs.request; a.tabs.request={}
    if request.kind==.None { return }
    ensure_editor_tab(a)
    if a.pending_index_edit.file!="" && a.catalog==nil {
        a.tabs.request=request; return
    }
    // Wait for the replacement catalog before rebuilding a suspended graph.
    if a.index_job!=nil && (a.catalog==nil && (request.kind==.Select || request.kind==.Close || request.kind==.RevealInExplorer) || a.catalog!=nil && a.catalog.syntax_pending && a.catalog.syntax_store==nil) {
        a.tabs.request=request; return
    }
    switch request.kind {
    case .None:
    case .New: new_editor_tab(a)
    case .Select: switch_editor_tab(a,request.index)
    case .Close: close_editor_tab(a,request.index)
    case .RevealInExplorer:
        if request.index<0 || request.index>=len(a.tabs.items) { return }
        switch_editor_tab(a,request.index)
        a.catalog_reveal_workspace=true
    case .Definition:
        new_editor_tab(a)
        source_follow_definition(a,request.definition)
    case .Explorer:
        selection:=request.explorer_selection
        entry:=view_selection_entry(a,selection)
        if selection.kind==.Declaration && entry==nil {
            a.status="The selected declaration is no longer available."
            return
        }
        new_editor_tab(a)
        catalog_open_selection(a,selection,entry)
    case .Packages,.Overview: project_map_tab(a,request.kind)
    case .MemoryOverview:
        if !memory_overview_available(a) { return }
        defer {
            v:=&a.cleanup_review
            if i:=request.invalidation_event-1; i>=0 && i<len(v.invalidation.index.events) { memory_invalidation_select(v,i) }
        }
        for tab,i in a.tabs.items { if tab.map_kind==.MemoryOverview { switch_editor_tab(a,i); return } }
        new_editor_tab(a); a.tabs.items[a.tabs.active].map_kind=.MemoryOverview
        a.cleanup_review.page=.Map
        a.status="See where memory comes from and how it is retired, then review allocators, owners and warnings."
    case .MemorySite:
        open_memory_site(a,request)
    }
}

editor_tabs_ui :: proc(a:^Editor) {
    ensure_editor_tab(a)
    ctx:=&a.ui; tabs:=&a.tabs; count:=len(tabs.items)
    if a.popup==.None {
        mods:=gfx.key_press_modifiers(.TAB)
        if gfx.key_pressed(.TAB) && mods.ctrl {
            step:=-1 if mods.shift else 1
            tabs.request={kind=.Select,index=(tabs.active+step+count)%count}
        }
        if gfx.key_pressed(.T) && gfx.key_press_modifiers(.T).ctrl { tabs.request={kind=.New} }
        if ctx.focus_id==0 && gfx.key_pressed(.W) && gfx.key_press_modifiers(.W).ctrl { tabs.request={kind=.Close,index=tabs.active} }
    }
    area:=a.graph_workspace
    if !panel(ctx,"Editor tabs",{area.x,44,area.width,EDITOR_TAB_BAR_HEIGHT},background=.CHROME) { return }
    menu_target:=-1
    defer {
        ui.end_window(ctx)
        if menu_target>=0 { open_editor_tab_menu(a,menu_target) }
    }
    row(ctx,ui.get_layout(ctx).body.h); r:=ui.layout_next(ctx)
    if r.w<=0 { return }
    colors:=&ctx.style.colors
    base:=r.y+r.h-1
    below:=44+EDITOR_TAB_BAR_HEIGHT-base-1
    ui.draw_rect(ctx,{i32(area.x),base+1,i32(area.width),below},colors[.WINDOW_BG])
    ui.draw_rect(ctx,{i32(area.x),base,i32(area.width),1},colors[.BORDER])
    control:=min(i32(32),r.w/6)
    min_tab_width :: 148
    visible:=min(count,max(1,int((r.w-control)/min_tab_width)))
    overflow:=visible<count
    if overflow { visible=max(1,int((r.w-3*control)/min_tab_width)) }
    if tabs.reveal || visible!=tabs.visible {
        tabs.first=clamp(tabs.first,max(0,tabs.active-visible+1),tabs.active)
        tabs.reveal=false; tabs.visible=visible
    }
    tabs.first=clamp(tabs.first,0,count-visible)
    if overflow {
        if tab_strip_control(ctx,"Previous tabs",{r.x,r.y,control,r.h},.ARROW_LEFT,tabs.first>0) { tabs.first=max(0,tabs.first-1) }
        r.x+=control; r.w-=2*control
    }
    width:=clamp((r.w-control)/i32(visible),1,244)
    previous_font:=ctx.style.font
    ctx.style.font=ui.Font(18)
    defer { ctx.style.font=previous_font }
    for i in tabs.first..<tabs.first+visible {
        active:=i==tabs.active
        title,symbol:=tabs.items[i].title,tabs.items[i].symbol
        if active { title,symbol=editor_tab_caption(a) }
        tab:=ui.Rect{r.x,r.y,max(1,width-3),r.h}
        close_width:=min(30,tab.w/3)
        close:=ui.Rect{tab.x+tab.w-close_width,tab.y,close_width,tab.h}
        label:=ui.Rect{tab.x,tab.y,tab.w-close_width,tab.h}
        ui_id(ctx,i)
        hovered:=ui.hot(ctx,tab)
        border:=colors[.SPLITTER_LINE if active || hovered else .BORDER]
        fill:=colors[.WINDOW_BG if active else .BASE_HOVER if hovered else .PANEL_BG]
        ui.draw_tab_surface(ctx,tab,border,fill,active,corner=3)
        if ui.button_pressed(ctx,ui.get_id(ctx,"Select"),label) { tabs.request={kind=.Select,index=i} }
        if label.w>=28 {
            draw_editor_tab_symbol(ctx,symbol,{tab.x+8,tab.y+(tab.h-16)/2,16,16})
            label.x+=26; label.w-=26
        }
        ui.draw_control_text(ctx,fit_text(title,f32(max(0,label.w-2*ctx.style.padding)),ui_font_size(ctx.style.font)),label,.TEXT if active else .SECONDARY_TEXT)
        if tab_strip_control(ctx,"Close tab",close,.CLOSE,true,frame_inset=1) { tabs.request={kind=.Close,index=i} }
        ui.pop_id(ctx)
        if a.popup==.None && ui.hot(ctx,tab) && gfx.mouse_released(.RIGHT) {
            menu_target=i
        }
        r.x+=width
    }
    if overflow {
        if tab_strip_control(ctx,"Next tabs",{r.x,r.y,control,r.h},.ARROW_RIGHT,tabs.first+visible<count) { tabs.first=min(count-visible,tabs.first+1) }
        r.x+=control
    }
    add:=ui.Rect{r.x,r.y,control,r.h}
    add_id:=ui.get_id(ctx,"New tab")
    ui.draw_control_frame(ctx,add_id,add,.BUTTON,{.FLAT})
    ui.draw_icon(ctx,.PLUS,add,ctx.style.colors[.TEXT])
    if ui.button_pressed(ctx,add_id,add) { tabs.request={kind=.New} }
}

editor_tab_has_source_selection :: proc(a:^Editor) -> bool {
    selection:=catalog_workspace_selection(a)
    return selection.path!="" || selection.entry_key!=""
}

open_editor_tab_menu :: proc(a:^Editor,index:int) {
    mouse:=gfx.mouse_position()
    a.tabs.menu_index=index
    a.tabs.menu_open_frame=a.ui.frame
    a.tabs.menu_position={mouse.x,mouse.y}
    a.tabs.menu_pressed=false
    ui.set_focus(&a.ui,0)
    a.popup=.EditorTabMenu
    ui.open_popup(&a.ui,popup_title(a.popup))
}

editor_tab_menu_ui :: proc(a:^Editor,w,h:i32) {
    ctx:=&a.ui
    index:=a.tabs.menu_index
    if index<0 || index>=len(a.tabs.items) { close_popup(a); return }
    enabled:=a.catalog!=nil && (editor_tab_has_source_selection(a) if index==a.tabs.active else a.tabs.items[index].has_source_selection)
    width:=ctx.text_width(ctx.style.font,EDITOR_TAB_REVEAL_LABEL)+4*MENU_PADDING+2*MENU_LABEL_PADDING
    rect:=pointer_menu_rect(a.tabs.menu_position,w,h,width,MENU_ROW_HEIGHT+2*MENU_PADDING)
    outside_click:=!ui.contains(rect,ctx.mouse_pos) && (gfx.mouse_pressed(.LEFT) || gfx.mouse_pressed(.MIDDLE))
    if !gfx.focused() || a.tabs.menu_open_frame!=ctx.frame && (gfx.mouse_pressed(.RIGHT) || outside_click) {
        close_popup(a)
        return
    }
    padding:=ctx.style.padding
    ctx.style.padding=MENU_PADDING
    defer { ctx.style.padding=padding }
    if !ui.begin_window(ctx,popup_title(.EditorTabMenu),rect,{.NO_TITLE,.NO_CLOSE,.NO_RESIZE,.NO_SCROLL}) { return }
    defer ui.end_window(ctx)
    ui.draw_box(ctx,rect,ctx.style.colors[.BORDER])
    row(ctx,min(MENU_ROW_HEIGHT,max(1,rect.h-2*MENU_PADDING)))
    item:=ui.layout_next(ctx)
    id:=ui.get_id(ctx,EDITOR_TAB_REVEAL_LABEL)
    if enabled {
        ui.register_focus(ctx,id,item)
        if gfx.key_pressed(.DOWN) || gfx.key_pressed(.UP) { ui.set_focus(ctx,id) }
        if gfx.mouse_pressed(.LEFT) { a.tabs.menu_pressed=ui.pressed_over(ctx,item) }
    }
    menu_draw_row(ctx,item,EDITOR_TAB_REVEAL_LABEL,"",enabled,enabled && (ui.hot(ctx,item) || ctx.focus_id==id))
    if enabled && (a.tabs.menu_pressed && ui.released_over(ctx,item) || gfx.key_pressed(.RETURN) || gfx.key_pressed(.KP_ENTER)) {
        close_popup(a)
        a.tabs.request={kind=.RevealInExplorer,index=index}
    }
    if gfx.mouse_released(.LEFT) { a.tabs.menu_pressed=false }
}

tab_strip_control :: proc(ctx:^ui.Context,label:string,r:ui.Rect,icon:ui.Icon,enabled:bool,frame_inset:=i32(0)) -> bool {
    id:=ui.get_id(ctx,label)
    if enabled {
        frame:=ui.Rect{r.x+frame_inset,r.y+frame_inset,r.w-2*frame_inset,r.h-2*frame_inset}
        ui.draw_control_frame(ctx,id,frame,.BUTTON,{.FLAT})
    }
    ui.draw_icon(ctx,icon,r,ctx.style.colors[.SECONDARY_TEXT if enabled else .DISABLED_TEXT])
    return enabled && ui.button_pressed(ctx,id,r)
}
