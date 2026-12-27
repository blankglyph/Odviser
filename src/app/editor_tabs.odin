package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:reflect"
import "core:slice"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

EDITOR_TAB_BAR_HEIGHT :: 44
EDITOR_TAB_REVEAL_LABEL :: "Reveal in Source Explorer"
Editor_Tab_Symbol :: union { e.Catalog_Kind, Catalog_Tree_Kind, ui.Icon }

Editor_Tab_Content :: struct {
    active_graph:e.Id,
    initial_navigation:bool, // Waiting for the first catalog to choose a projection.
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
    group_by_file,compact_packages:bool,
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

Tab_Action :: enum { None, New, Select, Close, RevealInExplorer, Explorer, Definition, Packages, Overview, MemoryOverview, MemorySite, SourceFile, Follow, State, StateSite }
Tab_Request :: struct {
    kind:Tab_Action,
    index:int,
    explorer_selection:View_Selection,
    definition:Source_Definition,
    state:State_Request,
    new_source_tab:bool,
    memory_entry:^e.Catalog_Entry,
    source:e.Source_Location,
    path:Memory_Graph_Path,
    memory_destination:Maybe(Memory_Investigation_View),
    site_generation,site_row:int, // pending allocation browser, one-based row
    invalidation_event:int, // one-based selection to apply after restoring the overview tab
}

Editor_Tab :: struct {
    state_page:^State_Page,
    content:Editor_Tab_Content,
    location:Nav_Location,
    workspace_tab:^Workspace_Tab_State,
    has_graph,reindexed,has_source_selection:bool,
    refreshing:bool, // workspace_tab is an owned live bookmark, not a decoded session record.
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
    menu:Pointer_Action_Menu,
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
    free_state_page(tab.state_page)
    drop_refresh_bookmark(tab)
    page:=&tab.content
    release_source_state(page); delete(page.source_history.entries)
    destroy_source_outline(&page.source_outline)
    delete(page.source_find.matches)
    delete(tab.location.selection)
    delete(tab.title,runtime.heap_allocator())
    free(tab,runtime.heap_allocator())
}

clear_editor_tabs :: proc(a:^Editor) {
    retire_state(a,true)
    a.state_explorer={}
    clear_cleanup_review(&a.cleanup_review)
    delete(a.source_find.matches); a.source_find={}
    for tab in a.tabs.items { free_editor_tab(tab) }
    delete(a.tabs.items)
    a.tabs={}
}

editor_tab_caption :: proc(a:^Editor) -> (string,Editor_Tab_Symbol) {
    if p:=state_page(a); p!=nil {
        if p.contracts { return "Read-only contracts",ui.Icon.SEARCH }
        if p.key.owner=="" { return "State Explorer",ui.Icon.SEARCH }
        if p.key.input>0 { return fmt.tprintf("State · %s(%s)",p.key.owner,p.key.field),ui.Icon.SEARCH }
        return fmt.tprintf("State · %s%s%s",p.key.owner,"." if p.key.field!="" else "",p.key.field),ui.Icon.SEARCH
    }
    if len(a.tabs.items)>0 {
        tab:=a.tabs.items[a.tabs.active]
        if tab.workspace_tab!=nil { return tab.workspace_tab.title,tab.symbol }
    }
    if cleanup_tab_active(a) { return "Memory overview",ui.Icon.MEMORY }
    if a.view_mode==.Source {
        content:=&a.source_view_content
        if content.title!="" {
            if kind,ok:=content.declaration_kind.?; ok { return content.title,kind }
            if e.markdown_path(content.file) { return content.title,ui.Icon.MARKDOWN }
            return content.title,Catalog_Tree_Kind.File
        }
        if a.explorer_selected_path!="" { return filepath.base(a.explorer_selected_path),a.explorer_selected_kind }
    } else if g:=current_graph(a); g!=nil {
        if relation_view(a) {
            if a.relation_focus=="" {
                if a.relation_overview { return "Project overview",ui.Icon.BRAND }
                if package_relationship_view(a) { return "Project packages",Catalog_Tree_Kind.Directory }
                return g.name,ui.Icon.BRAND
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
    if p:=tab.state_page; p!=nil { p.scroll=ui.get_container(&a.ui,"State results").scroll.y }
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
    if tab.workspace_tab==nil {
        tab.source_scroll=ui.get_container(&a.ui,"Source view").scroll
        tab.outline_scroll=source_outline_container(a).scroll
    }
    tab.content=a.tab_content; a.tab_content={}
    a.viewing=false; a.view={}; a.relationship_files={}; a.view_key=""; a.scope=0; a.selected=0; a.inspect_id=0
    clear(&a.selection)
    a.node_input_edit={}; a.node_name_edit={}; a.node_type_edit={}; a.node_string_edit={}
    a.source_links.ready=false; a.source_links.hovered=false
    a.catalog_click_key=""; a.ui.active=0; a.ui.autoscroll={}; a.ui.scrollbar={}
    ui.set_focus(&a.ui,0)
    canvas_cache_invalidate(a); memory_forget(&a.memory_view)
}

// Refresh uses the same bookmark as Save, in runtime paths. The tab owns
// the temporary record and graph selection until installation or supersession.
// Histories and mode snapshots already belong to the session. Detach them
// so clearing the live view cannot truncate the suspended caller stack.
suspend_index_view :: proc(a:^Editor,tab:^Editor_Tab,index:int,page:^Editor_Tab_Content) {
    if tab.workspace_tab!=nil || page.initial_navigation || tab.map_kind==.MemoryOverview || tab.state_page!=nil { return }
    if page.view_mode==.Source {
        if page.source_view_content.file=="" { return }
    } else if index==a.tabs.active {
        if !a.viewing || current_graph(a)==nil { return }
    } else if !tab.has_graph || tab.location.kind==.Authored { return }

    heap:=runtime.heap_allocator()
    bookmark:Nav_Location
    saved:=new(Workspace_Tab_State,heap)
    saved^=capture_workspace_tab(a,index,&bookmark)
    // Captions, outline labels, source paths and projected selections can
    // borrow the outgoing graph, catalog or reference-counted document.
    saved.title=strings.clone(saved.title,heap)
    saved.outline_symbol=strings.clone(saved.outline_symbol,heap)
    session:=mem.dynamic_arena_allocator(&a.session_arena)
    saved.source_file=strings.clone(saved.source_file,session)
    saved.source_location.file=strings.clone(saved.source_location.file,session)
    if page.view_mode!=.Source { saved.selection=own_view_selection(a,saved.selection) }
    tab.workspace_tab=saved; tab.refreshing=true
    tab.source_scroll=saved.source_scroll; tab.outline_scroll=saved.outline_scroll
    tab.location={}; tab.has_graph=false // parked selection transferred to saved.graph
    page.navigation={}; page.mode_views={}
    page.catalog_selected_index= -1; page.entry_key=""; page.source_location={}
    if index!=a.tabs.active {
        source_buffer_release(&page.source_document_buffer); source_buffer_release(&page.source_text_buffer)
        page.source_document={}; page.source_text=""
        page.source_find.dirty=true
        destroy_source_outline(&page.source_outline)
    }
}

drop_refresh_bookmark :: proc(tab:^Editor_Tab) {
    if !tab.refreshing { return }
    saved:=tab.workspace_tab
    if graph,ok:=saved.graph.?; ok { delete(graph.selection) }
    heap:=runtime.heap_allocator()
    delete(saved.title,heap); delete(saved.outline_symbol,heap); free(saved,heap)
    tab.workspace_tab=nil; tab.refreshing=false
}

supersede_refresh :: proc(a:^Editor) {
    if len(a.tabs.items)==0 || a.workspace_to_restore!=nil { return }
    tab:=a.tabs.items[a.tabs.active]
    drop_refresh_bookmark(tab)
    tab.workspace_tab=nil
}

// Switch suspended views by identity. Mode history uses session storage,
// while the pending tab owns and releases its graph selection separately.
refresh_switch_mode :: proc(a:^Editor,mode:View_Mode) -> bool {
    if len(a.tabs.items)==0 || mode==.VisualCode { return false }
    tab:=a.tabs.items[a.tabs.active]
    if !tab.refreshing { return false }
    saved:=tab.workspace_tab
    if graph,ok:=saved.graph.?; ok {
        ids:=graph.selection
        graph.selection=slice.clone_to_dynamic(ids[:],mem.dynamic_arena_allocator(&a.session_arena))
        delete(ids)
        saved.mode_views[int(saved.mode)]={valid=true,location=graph,selection=saved.selection,
            navigation=saved.navigation,visual_code_selection_unavailable=saved.visual_code_unavailable}
        saved.graph=nil; saved.navigation={}
    }
    saved.mode=mode; a.view_mode=mode
    if mode==.Source {
        saved.source_file=saved.selection.entry_source.file
        saved.source_whole_file=saved.source_location.file!=""
        if saved.source_whole_file { saved.source_file=saved.source_location.file }
        a.source_view_selection=saved.selection
    } else {
        state:=&saved.mode_views[int(mode)]
        if state.valid && state.selection==saved.selection {
            location:=state.location
            location.selection=slice.clone_to_dynamic(location.selection[:],runtime.heap_allocator())
            saved.graph=location
            saved.navigation=slice.clone_to_dynamic(state.navigation[:],mem.dynamic_arena_allocator(&a.session_arena))
            a.relation_kind=location.relation_kind
            a.relation_focus=location.relation_focus
            a.relation_overview=location.kind==.Overview
        }
    }
    clear_mode_interaction(a)
    return true
}

invalidate_tab_catalogs :: proc(a:^Editor,suspend_views:=false) {
    invalidate_state(a,true)
    for tab,index in a.tabs.items {
        page:=&tab.content
        if index==a.tabs.active { page=&a.tab_content }
        if suspend_views { suspend_index_view(a,tab,index,page) }
        if index==a.tabs.active { continue }
        tab.reindexed=true
        if tab.state_page==nil { source_history_clear(&page.source_history) }
    }
    clear_cleanup_review(&a.cleanup_review,keep_rows=true)
}

install_workspace_tab :: proc(a:^Editor,tab:^Editor_Tab) {
    // Without a per-file store, keep the bookmark available for Save until
    // the syntax batch can actually reconstruct this projection.
    if a.catalog.syntax_pending && a.catalog.syntax_store==nil {
        if graph,ok:=tab.workspace_tab.graph.?; ok &&
           (graph.kind==.Body || graph.kind==.TypeRoot || graph.kind==.ImportRoot) { return }
    }
    if tab.reindexed || tab.refreshing {
        context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
        paths:=Workspace_Paths{root=a.root,catalog=a.catalog,rechecking=true,resolved=make(map[string]string,context.temp_allocator)}
        workspace_tab_paths(&paths,tab.workspace_tab)
        if paths.skipped { a.persistence.workspace_source_skipped=true }
    }
    restore_workspace_tab(a,tab.workspace_tab)
    ui.get_container(&a.ui,"Source view").scroll=tab.source_scroll
    source_outline_container(a).scroll=tab.outline_scroll
    drop_refresh_bookmark(tab)
    tab.workspace_tab=nil
}

activate_editor_tab :: proc(a:^Editor,index:int) {
    tab:=a.tabs.items[index]
    if p:=tab.state_page; p!=nil { ui.get_container(&a.ui,"State results").scroll.y=p.scroll }
    a.tabs.active=index; a.tabs.reveal=true
    a.catalog_reveal_workspace=true
    a.tab_content=tab.content; tab.content={}
    if a.initial_navigation && !tab.has_graph && a.catalog!=nil && a.workspace_to_restore==nil {
        // Discovery finished while this tab was parked.
        install_index_view(a,false)
    } else if tab.workspace_tab!=nil && a.workspace_to_restore==nil && a.catalog!=nil {
        install_workspace_tab(a,tab)
    } else if tab.has_graph {
        // Reconstruct from the current catalog/project. A tab never replays
        // saved node positions over edits made in another tab.
        selection,projection:=a.view_selection,a.view_selection_projection
        source,line,pane:=a.source_location,a.source_scroll,a.source_tab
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
    if tab.workspace_tab==nil { tab.reindexed=false }
    refresh_preview_source(a)
    ui.get_container(&a.ui,"Source view").scroll=tab.source_scroll
    source_outline_container(a).scroll=tab.outline_scroll
    delete(tab.location.selection); tab.location={}; tab.has_graph=false
    delete(tab.title,runtime.heap_allocator()); tab.title=""
    if tab.map_kind==.MemoryOverview { a.status="See where memory comes from and how it is retired, then review allocators, owners and warnings." }
}

new_editor_tab :: proc(a:^Editor) {
    preferred,links_enabled,side,depth:=a.preferred_view_mode,a.definition_links_enabled,a.source_side_tab,a.relation_depth
    documentation:=a.source_tab==DOCUMENTATION_TAB
    group_by_file,compact_packages:=a.group_by_file,a.compact_packages
    park_editor_tab(a)
    tab:=new(Editor_Tab,runtime.heap_allocator())
    tab.content.view_mode=.Source; tab.content.preferred_view_mode=preferred
    if documentation { tab.content.source_tab=DOCUMENTATION_TAB }
    tab.content.group_by_file=group_by_file; tab.content.compact_packages=compact_packages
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
    closing_overview:=a.tabs.items[index].map_kind==.MemoryOverview
    closing_state:=a.tabs.items[index].state_page!=nil
    free_editor_tab(a.tabs.items[index]); ordered_remove(&a.tabs.items,index)
    if active { activate_editor_tab(a,min(index,len(a.tabs.items)-1)) }
    else if index<a.tabs.active { a.tabs.active-=1 }
    if closing_overview { release_unused_memory_review(a) }
    if closing_state {
        for tab in a.tabs.items { if tab.state_page!=nil { a.tabs.reveal=true; return } }
        retire_state(a,false)
    }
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
        if kind==.Packages { a.compact_packages=true }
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

request_source_file_tab :: proc(a:^Editor,source:e.Source_Location) {
    location:=source
    location.file=strings.clone(location.file,mem.dynamic_arena_allocator(&a.session_arena))
    a.tabs.request={kind=.SourceFile,source=location}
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
    needs_catalog:=request.kind==.RevealInExplorer
    if a.workspace_to_restore==nil && (request.kind==.Select || request.kind==.Close) {
        // A tab opened from the filesystem preview has no suspended graph.
        // Closing the active tab can also activate a suspended neighbor.
        target:=request.index
        if request.kind==.Close && target==a.tabs.active && len(a.tabs.items)>1 {
            target=target+1 if target+1<len(a.tabs.items) else target-1
        }
        needs_catalog=target>=0 && target<len(a.tabs.items) && a.tabs.items[target].reindexed
    }
    if a.index_job!=nil && (a.catalog==nil && needs_catalog || a.catalog!=nil && a.catalog.syntax_pending && a.catalog.syntax_store==nil) {
        // State tabs manage their own pending syntax and cancellation.
        closing_state:=request.kind==.Close && request.index>=0 && request.index<len(a.tabs.items) && a.tabs.items[request.index].state_page!=nil
        if !closing_state && request.kind!=.State { a.tabs.request=request; return }
    }
    switch request.kind {
    case .None:
    case .New: new_editor_tab(a)
    case .State: open_state_tab(a,request.state)
    case .StateSite:
        if p:=state_page(a); p!=nil && p.result.status==.Ready {
            if !source_follow_definition(a,request.definition,new_tab=request.new_source_tab) {
                p.error="Source changed or unavailable. Refresh before navigating to this site."
            }
        }
    case .Select: switch_editor_tab(a,request.index)
    case .Close: close_editor_tab(a,request.index)
    case .RevealInExplorer:
        if request.index<0 || request.index>=len(a.tabs.items) { return }
        switch_editor_tab(a,request.index)
        a.catalog_reveal_workspace=true
    case .Definition,.Follow:
        source_follow_definition(a,request.definition,new_tab=request.kind==.Definition)
    case .SourceFile:
        open_source(a,request.source,.New_Tab)
    case .Explorer:
        selection:=request.explorer_selection
        if d,ok:=foreign_tree_destination(a,selection); ok { source_follow_definition(a,d,new_tab=true); return }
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
        if request.site_row>0 { open_pending_memory_site(a,request) }
        else { open_memory_site(a,request) }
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
        if gfx.key_pressed(.W) && gfx.key_press_modifiers(.W).ctrl && editor_shortcuts_available(a) { tabs.request={kind=.Close,index=tabs.active} }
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
    a.tabs.menu_index=index
    open_pointer_action_menu(a,&a.tabs.menu,.EditorTabMenu,gfx.mouse_position())
}

editor_tab_menu_ui :: proc(a:^Editor,w,h:i32) {
    index:=a.tabs.menu_index
    if index<0 || index>=len(a.tabs.items) { close_popup(a); return }
    enabled:=a.catalog!=nil && (editor_tab_has_source_selection(a) if index==a.tabs.active else a.tabs.items[index].has_source_selection)
    if pointer_action_menu(a,&a.tabs.menu,w,h,EDITOR_TAB_REVEAL_LABEL,enabled) {
        a.tabs.request={kind=.RevealInExplorer,index=index}
    }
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
