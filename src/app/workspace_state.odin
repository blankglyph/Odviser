package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import e "../engine"
import ui "../ui"

WORKSPACE_STATE_VERSION :: 2

Workspace_Tab_State :: struct {
    title:string,
    mode,preferred_mode:View_Mode,
    map_kind:Tab_Action,
    graph:Maybe(Nav_Location),
    selection:View_Selection,
    navigation:[dynamic]Nav_Location,
    mode_views:[3]Mode_View,
    relation_depth:int,
    relationship_filters:Maybe(e.Relationship_Filter),
    group_by_file,visual_code_unavailable,definition_links:bool,
    source_file:string,
    source_whole_file:bool,
    source_location:e.Source_Location,
    source_target,source_pane,source_line:int,
    outline_symbol:string,
    outline_symbol_kind:Maybe(e.Catalog_Kind),
    outline_file_caption:bool,
    source_side:Source_Side_Tab,
    source_scroll,outline_scroll:ui.Vec2,
}

Workspace_Memory_List :: struct {
    search:string,
    group:Memory_Group,
    level:Memory_Level,
    trace:Memory_Trace_Filter,
    intentional_only:bool,
    scroll:i32,
}

Workspace_Memory_State :: struct {
    page:Memory_Page,
    section:Overview_Section,
    resets,channels:string,
    handoff_stage:e.Handoff_Stage,
    show_limits:bool,
    lists:[Overview_Section]Workspace_Memory_List,
}

Workspace_State :: struct {
    version,active_tab:int,
    tabs:[]Workspace_Tab_State,
    search,package_filter,tag_filter:string,
    hidden_kinds:Catalog_Kinds,
    dependencies,tests,inactive,favorites,filters_open:bool,
    expanded,filtered_expanded:map[string]bool,
    explorer_scroll:ui.Vec2,
    graph_sidebar_open:bool,
    graph_sidebar_width:f32,
    left_width,right_width,bottom_height:f32,
    memory_details:map[string]f32, // Memory overview split by page name; missing: the default
    memory:Maybe(Workspace_Memory_State),
}

editor_workspace_path :: proc(a:^Editor) -> string {
    if a.explore_only { return e.join_path(e.metadata_dir(a.root),"exploration-workspace.json") }
    return e.join_path(e.metadata_dir(a.root),"workspace.json")
}

// Serialize tab bookmarks and source identities. The catalog, source buffers,
// and rendered projections are rebuilt when the workspace is reopened.
save_editor_workspace :: proc(a:^Editor) -> string {
    if a.workspace_to_restore!=nil || len(a.tabs.items)==0 {
        if a.persistence.workspace_dirty { return "Cannot save panel changes until the workspace is ready." }
        return ""
    }
    if a.protected_project || a.persistence.workspace_unreadable { return "Cannot replace unreadable workspace metadata." }
    err:=write_editor_workspace(a)
    a.persistence.workspace_failed=err!=""
    if err=="" { a.persistence.workspace_dirty=false }
    return err
}

write_editor_workspace :: proc(a:^Editor) -> string {
    path:=editor_workspace_path(a)
    if err:=e.validate_plain_path(path); err!="" { return err }
    if metadata_read_denied(path) { return "Cannot replace unreadable workspace metadata." }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator:=context.allocator
    context.allocator=mem.dynamic_arena_allocator(&arena)
    state:=Workspace_State{
        version=WORKSPACE_STATE_VERSION,active_tab=a.tabs.active,
        tabs=make([]Workspace_Tab_State,len(a.tabs.items)),
        search=text_get(&a.query),package_filter=text_get(&a.filter_package),tag_filter=text_get(&a.filter_tag),
        hidden_kinds=a.hidden_catalog_kinds,dependencies=a.include_dependencies,tests=a.include_tests,
        inactive=a.show_inactive,favorites=a.favorite_only,filters_open=a.catalog_filters_open,
        expanded=a.catalog_expanded.states,filtered_expanded=a.catalog_filter_expanded.states,
        explorer_scroll=catalog_tree_container(a).scroll,
        graph_sidebar_open=a.graph_sidebar_open,graph_sidebar_width=a.graph_sidebar_width,
        left_width=a.left_width,right_width=a.right_width,bottom_height=a.bottom_height,
    }
    for share,page in a.memory_details_share {
        if share>0 { state.memory_details[fmt.aprint(page)]=share }
    }
    active_bookmark:Nav_Location
    defer delete(active_bookmark.selection)
    for tab,i in a.tabs.items {
        if tab.map_kind==.MemoryOverview { state.memory=capture_workspace_memory(a) }
        if tab.workspace_tab!=nil {
            state.tabs[i]=tab.workspace_tab^
            continue
        }
        page:=&tab.content
        title:=tab.title
        selection:View_Selection
        scroll,outline:=tab.source_scroll,tab.outline_scroll
        graph:Maybe(Nav_Location)
        if i==a.tabs.active {
            page=&a.tab_content
            title,_=editor_tab_caption(a)
            selection=current_view_selection(a)
            scroll=ui.get_container(&a.ui,"Source view").scroll
            outline=source_outline_container(a).scroll
            if g:=current_graph(a); g!=nil {
                active_bookmark=capture_navigation(a,g,tab_bookmark=true)
                graph=active_bookmark
            }
        } else {
            selection=parked_workspace_selection(a,page)
            if tab.has_graph { graph=tab.location }
        }
        outline_symbol:=""
        outline_kind:Maybe(e.Catalog_Kind)
        if selected:=page.source_outline.selected; selected>0 && selected<=len(page.source_outline.symbols) {
            symbol:=&page.source_outline.symbols[selected-1]
            outline_symbol=symbol.name; outline_kind=symbol.catalog_kind
        }
        state.tabs[i]={
            title=title,mode=page.view_mode,preferred_mode=page.preferred_view_mode,map_kind=tab.map_kind,
            graph=graph,selection=selection,navigation=page.navigation,mode_views=page.mode_views,
            relation_depth=page.relation_depth,relationship_filters=page.relationship_filters,group_by_file=page.group_by_file,
            visual_code_unavailable=page.visual_code_selection_unavailable,definition_links=page.definition_links_enabled,
            source_file=page.source_view_content.file,source_whole_file=page.source_view_content.whole_file,
            source_location=page.source_location,source_target=page.source_view_target_line,outline_symbol=outline_symbol,
            outline_symbol_kind=outline_kind,outline_file_caption=page.source_outline.file_caption,
            source_pane=page.source_tab,source_line=page.source_scroll,source_side=page.source_side_tab,
            source_scroll=scroll,outline_scroll=outline,
        }
    }
    workspace_paths(&state,a,saving=true)
    data,err:=json.marshal(state,{pretty=true,use_enum_names=true})
    if err!=nil { return "Could not encode workspace state." }
    context.allocator=allocator
    return e.write_metadata_file(path,data)
}

load_editor_workspace :: proc(a:^Editor) {
    a.workspace_to_restore=nil
    path:=editor_workspace_path(a)
    if a.protected_project || e.validate_plain_path(path)!="" { return }
    context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
    data,err:=os.read_entire_file(path,context.temp_allocator)
    if err!=nil { a.persistence.workspace_unreadable=err==.Permission_Denied || os.exists(path); return }
    state:=new(Workspace_State)
    if json.unmarshal(data,state)!=nil || len(state.tabs)==0 { return }
    if state.version!=1 && state.version!=WORKSPACE_STATE_VERSION { return }
    a.workspace_to_restore=state
    if state.left_width>0 && state.right_width>0 && state.bottom_height>0 {
        a.left_width=state.left_width; a.right_width=state.right_width; a.bottom_height=state.bottom_height
    }
    for page in Memory_Page {
        if share,ok:=state.memory_details[fmt.tprint(page)]; ok && share>0 && share<1 { a.memory_details_share[page]=share }
    }
}

restore_editor_workspace :: proc(a:^Editor) -> bool {
    state:=a.workspace_to_restore
    if state==nil { return false }
    a.workspace_to_restore=nil
    // Resolve even parked tabs before their outline icons can read a file.
    {
        context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
        workspace_paths(state,a,saving=false)
    }
    clear_editor_tabs(a)
    release_source_state(a)
    delete(a.source_history.entries)
    destroy_source_outline(&a.source_outline)
    a.tab_content={}
    a.viewing=false; a.view={}; a.view_key=""; a.relationship_files={}
    a.scope=0; a.selected=0; a.inspect_id=0; clear(&a.selection)

    text_set(&a.query,state.search)
    text_set(&a.filter_package,state.package_filter)
    text_set(&a.filter_tag,state.tag_filter)
    a.hidden_catalog_kinds=state.hidden_kinds
    a.include_dependencies=state.dependencies; a.include_tests=state.tests; a.show_inactive=state.inactive
    a.favorite_only=state.favorites; a.catalog_filters_open=state.filters_open
    clear_catalog_tree_expansion(&a.catalog_expanded)
    clear_catalog_tree_expansion(&a.catalog_filter_expanded)
    for key,open in state.expanded { set_catalog_tree_expansion(&a.catalog_expanded,key,open) }
    for key,open in state.filtered_expanded { set_catalog_tree_expansion(&a.catalog_filter_expanded,key,open) }
    a.catalog_filter_hash=catalog_tree_filter_signature(a)
    a.catalog_reset_scroll=false
    catalog_tree_container(a).scroll=state.explorer_scroll
    a.graph_sidebar_open=state.graph_sidebar_open
    if state.graph_sidebar_width>0 { a.graph_sidebar_width=state.graph_sidebar_width }

    heap:=runtime.heap_allocator()
    a.tabs.items=make([dynamic]^Editor_Tab,0,len(state.tabs),heap)
    for &saved in state.tabs {
        tab:=new(Editor_Tab,heap)
        tab.workspace_tab=&saved
        tab.title=strings.clone(saved.title,heap)
        tab.source_scroll=saved.source_scroll; tab.outline_scroll=saved.outline_scroll
        tab.has_source_selection=saved.source_file!="" || saved.selection.path!="" || saved.selection.entry_key!=""
        tab.symbol=Catalog_Tree_Kind.File
        #partial switch saved.map_kind {
        case .Overview: tab.map_kind=.Overview; tab.symbol=ui.Icon.BRAND
        case .Packages: tab.map_kind=.Packages; tab.symbol=Catalog_Tree_Kind.Directory
        case .MemoryOverview: tab.map_kind=.MemoryOverview; tab.symbol=ui.Icon.MEMORY
        case:
            if saved.mode==.Source && saved.source_whole_file {
                if kind,ok:=workspace_outline_icon(a,&saved).?; ok { tab.symbol=kind }
            } else if entry:=workspace_tab_entry(a,saved.selection); entry!=nil { tab.symbol=entry.kind }
        }
        append(&a.tabs.items,tab)
    }
    a.workspace_memory_to_restore=state.memory
    if memory,ok:=state.memory.?; ok { a.cleanup_review.page=memory.page }
    activate_editor_tab(a,clamp(state.active_tab,0,len(a.tabs.items)-1))
    // Keep the saved Explorer expansion and camera on initial restore.
    a.catalog_reveal_workspace=false
    a.framed=true
    a.graph_sidebar_layout_mode=a.view_mode
    graph_sidebar_apply_canvas(a,0,compensate=false)
    return true
}

parked_workspace_selection :: proc(a:^Editor,page:^Editor_Tab_Content) -> View_Selection {
    if page.view_mode==.Source { return page.source_view_selection }
    if page.view_selection.kind!=.None { return page.view_selection }
    if page.entry_key!="" {
        if a.catalog!=nil && page.catalog_selected_index>=0 && page.catalog_selected_index<len(a.catalog.entries) {
            entry:=&a.catalog.entries[page.catalog_selected_index]
            if entry.key==page.entry_key { return declaration_view_selection(entry) }
        }
        return {kind=.Declaration,entry_key=page.entry_key}
    }
    return {}
}

workspace_tab_entry :: proc(a:^Editor,selection:View_Selection) -> ^e.Catalog_Entry {
    if entry:=view_selection_entry(a,selection); entry!=nil { return entry }
    if a.catalog!=nil && selection.entry_key!="" { return e.unique_active_catalog_entry(a.catalog,selection.entry_key) }
    return nil
}

workspace_outline_icon :: proc(a:^Editor,saved:^Workspace_Tab_State) -> Maybe(e.Catalog_Kind) {
    if saved.outline_file_caption || saved.outline_symbol=="" || saved.source_target<=0 { return nil }
    if saved.outline_symbol_kind!=nil { return saved.outline_symbol_kind }

    // An older workspace stores the symbol's name and line, even when the
    // Explorer selection is just its file. Resolve that bookmark directly.
    if a.catalog!=nil {
        for entry in a.catalog.entries {
            if entry.name==saved.outline_symbol && entry.source.line==saved.source_target &&
               same_path(entry.source.file,saved.source_file) { return entry.kind }
        }
    }
    // Older member bookmarks do not necessarily have their own catalog entry.
    content:=source_content_for_file(saved.source_file)
    symbols,_:=source_outline_symbols(content,context.temp_allocator)
    if at:=source_outline_find(symbols[:],saved.outline_symbol,saved.source_target); at>=0 { return symbols[at].catalog_kind }
    return nil
}

restore_workspace_tab :: proc(a:^Editor,saved:^Workspace_Tab_State) {
    a.view_mode=saved.mode
    a.preferred_view_mode=saved.preferred_mode
    a.group_by_file=saved.group_by_file
    a.relation_depth=clamp(saved.relation_depth,1,e.MAX_RELATION_DEPTH)
    a.relationship_filters=saved.relationship_filters
    a.definition_links_enabled=saved.definition_links
    a.source_side_tab=saved.source_side
    selection:=saved.selection
    entry:=workspace_tab_entry(a,selection)
    if entry!=nil { selection.entry_key=entry.key; selection.entry_source=entry.source }

    restored:=false
    if graph,ok:=saved.graph.?; ok {
        graph.options=projection_options(a)
        graph.catalog_selected_index=-1
        // Source edits can move a declaration while retaining its identity.
        if graph.kind==.Body {
            if body:=visual_code_entry_identity(a,graph.body_entry_key,graph.body_source); body!=nil { graph.body_source=body.source }
        }
        restored=restore_navigation(a,graph)
    }
    set_catalog_selected_entry(a,entry)
    if restored {
        if selection.kind!=.None { retain_view_selection(a,selection) }
        if saved.source_location.file!="" { open_source(a,saved.source_location) }
    } else {
        a.view_mode=.Source
        file:=saved.source_file
        if file=="" && saved.mode!=.Source { file=selection.entry_source.file }
        if file!="" {
            if saved.mode==.Source && !saved.source_whole_file && entry!=nil {
                set_source_view_content(a,source_content_for_entry(entry))
            } else {
                location:=saved.source_location
                location.file=file
                open_source(a,location)
            }
            a.source_view_target_line=clamp(saved.source_target,0,a.source_view_content.last_line)
            if saved.outline_symbol!="" && a.source_view_target_line>0 {
                a.source_outline.selected=source_outline_find(a.source_outline.symbols[:],saved.outline_symbol,a.source_view_target_line)+1
            }
            a.source_outline.file_caption=saved.outline_file_caption
            a.source_view_reset_scroll=false
            a.source_outline.reset_scroll=false
        }
        a.source_view_selection=selection
        if selection.kind==.Container {
            a.explorer_selected_path=selection.path
            a.explorer_selected_kind=selection.container_kind
        }
    }
    a.visual_code_selection_unavailable=saved.visual_code_unavailable || saved.mode!=.Source && !restored
    a.source_tab=saved.source_pane
    a.source_scroll=saved.source_line
    a.navigation=saved.navigation
    a.mode_views=saved.mode_views
}


capture_workspace_memory :: proc(a:^Editor) -> Workspace_Memory_State {
    if saved,ok:=a.workspace_memory_to_restore.?; ok { return saved }
    v:=&a.cleanup_review
    result:=Workspace_Memory_State{
        page=v.page,section=v.overview_section,resets=text_get(&v.filter),channels=text_get(&v.channel_filter),
        handoff_stage=v.handoff_stage,show_limits=v.show_limits,
    }
    for &list,section in v.lists {
        f:=&list.filter
        result.lists[section]={
            search=string(f.bytes[:f.length]),group=f.group,level=f.level,trace=f.trace,
            intentional_only=f.intentional_only,scroll=list.scroll,
        }
    }
    return result
}

restore_workspace_memory :: proc(a:^Editor) {
    saved,ok:=a.workspace_memory_to_restore.?
    if !ok { return }
    a.workspace_memory_to_restore=nil
    v:=&a.cleanup_review
    v.page=saved.page; v.overview_section=saved.section
    v.handoff_stage=saved.handoff_stage; v.show_limits=saved.show_limits
    text_set(&v.filter,saved.resets)
    text_set(&v.channel_filter,saved.channels)
    for item,section in saved.lists {
        list:=&v.lists[section]
        f:=&list.filter
        f.length=min(len(item.search),len(f.bytes)-1)
        copy(f.bytes[:],transmute([]u8)item.search[:f.length])
        f.group=item.group; f.level=item.level; f.trace=item.trace; f.intentional_only=item.intentional_only
        list.scroll=item.scroll; list.restore_scroll=true
    }
}
