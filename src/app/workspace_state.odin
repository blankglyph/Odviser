package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import e "../engine"
import ui "../ui"

WORKSPACE_STATE_VERSION :: 2

Workspace_Tab_State :: struct {
    title:string,
    initial_navigation:bool,
    mode,preferred_mode:View_Mode,
    map_kind:Tab_Action,
    state_contracts:bool `json:"state_contracts,omitempty"`,
    state_target:Maybe(State_Key) `json:"state_target,omitempty"`,
    graph:Maybe(Nav_Location),
    selection:View_Selection,
    navigation:[dynamic]Nav_Location,
    mode_views:[3]Mode_View,
    relation_depth:int,
    relationship_filters:Maybe(e.Relationship_Filter),
    group_by_file,visual_code_unavailable,definition_links:bool,
    compact_packages:bool `json:"compact_packages,omitempty"`,
    source_file:string,
    source_whole_file:bool,
    markdown_raw:bool `json:"markdown_raw,omitempty"`,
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
    reset_label_width:i32,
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
    if len(a.tabs.items)==0 {
        if !a.persistence.workspace_dirty { return "" }
        ensure_editor_tab(a)
    }
    if a.protected_project || a.persistence.workspace_unreadable { return "Cannot replace unreadable workspace metadata." }
    err:=write_editor_workspace(a)
    a.persistence.workspace_failed=err!=""
    if err=="" { a.persistence.workspace_dirty=false }
    return err
}

// A pending bookmark still has disk paths, but its controls are already live.
capture_workspace_controls :: proc(saved:^Workspace_Tab_State,page:^Editor_Tab_Content) {
    saved.mode=page.view_mode; saved.preferred_mode=page.preferred_view_mode
    saved.initial_navigation=page.initial_navigation && workspace_can_start_navigation(saved)
    saved.relation_depth=page.relation_depth; saved.relationship_filters=page.relationship_filters
    saved.compact_packages=page.compact_packages
    saved.group_by_file=page.group_by_file; saved.definition_links=page.definition_links_enabled
    saved.source_side=page.source_side_tab; saved.source_pane=page.source_tab
}

// Only an explicitly pending tab can request default navigation. A missing
// source or an unresolved declaration must never turn into a startup request.
workspace_can_start_navigation :: proc(tab:^Workspace_Tab_State) -> bool {
    return tab.mode!=.Source && tab.map_kind==.None && tab.graph==nil &&
           tab.selection=={} && tab.source_file=="" && tab.source_location.file=="" &&
           len(tab.navigation)==0
}

// The active graph selection is independently allocated. Parked tabs
// already own theirs. All other fields borrow the current tab and view.
capture_workspace_tab :: proc(a:^Editor,i:int,active_bookmark:^Nav_Location) -> Workspace_Tab_State {
    tab:=a.tabs.items[i]
    page:=&tab.content
    if i==a.tabs.active { page=&a.tab_content }
    title:=tab.title
    if p:=tab.state_page; p!=nil {
        if i==a.tabs.active { title,_=editor_tab_caption(a) }
        saved:=Workspace_Tab_State{title=title,mode=.Source,preferred_mode=page.preferred_view_mode,definition_links=true,map_kind=.State}
        saved.state_contracts=p.contracts
        if p.key.owner!="" && !filepath.is_abs(p.key.file) { saved.state_target=p.key }
        return saved
    }
    selection:View_Selection
    scroll,outline:=tab.source_scroll,tab.outline_scroll
    graph:Maybe(Nav_Location)
    if i==a.tabs.active {
        title,_=editor_tab_caption(a)
        selection=current_view_selection(a)
        scroll=ui.get_container(&a.ui,"Source view").scroll
        outline=source_outline_container(a).scroll
        if g:=current_graph(a); g!=nil {
            active_bookmark^=capture_navigation(a,g,tab_bookmark=true)
            graph=active_bookmark^
        }
    } else {
        selection=parked_workspace_selection(a,page)
        if tab.has_graph { graph=tab.location }
    }
    outline_symbol:=""
    outline_kind:Maybe(e.Catalog_Kind)
    if selected:=page.source_outline.selected; selected>0 && selected<=len(page.source_outline.symbols) {
        symbol:=&page.source_outline.symbols[selected-1]
        outline_symbol=symbol.name
        if !e.markdown_path(page.source_view_content.file) { outline_kind=symbol.catalog_kind }
    }
    saved:=Workspace_Tab_State{
        title=title,map_kind=tab.map_kind,
        graph=graph,selection=selection,navigation=page.navigation,mode_views=page.mode_views,
        visual_code_unavailable=page.visual_code_selection_unavailable,
        markdown_raw=page.markdown_raw,source_file=page.source_view_content.file,source_whole_file=page.source_view_content.whole_file,
        source_location=page.source_location,source_target=page.source_view_target_line,outline_symbol=outline_symbol,
        outline_symbol_kind=outline_kind,outline_file_caption=page.source_view_content.whole_file,
        source_line=page.source_scroll,
        source_scroll=scroll,outline_scroll=outline,
    }
    capture_workspace_controls(&saved,page)
    return saved
}

write_editor_workspace :: proc(a:^Editor) -> string {
    arena:mem.Dynamic_Arena
    heap:=runtime.heap_allocator()
    mem.dynamic_arena_init(&arena,heap,heap)
    defer mem.dynamic_arena_destroy(&arena)
    allocator:=context.allocator
    context.allocator=mem.dynamic_arena_allocator(&arena)
    path:=editor_workspace_path(a)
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
        reset_label_width=a.reset_label_width,
        // Memory controls survive tab closure and analysis teardown. Only
        // the tab list determines whether Overview reopens on startup.
        memory=capture_workspace_memory(a),
    }
    for share,page in a.memory_details_share {
        if share>0 { state.memory_details[fmt.aprint(page)]=share }
    }
    paths:=Workspace_Paths{root=a.root,saving=true,resolved=make(map[string]string,context.temp_allocator)}
    active_bookmark:Nav_Location
    defer delete(active_bookmark.selection)
    for tab,i in a.tabs.items {
        page:=&tab.content
        if i==a.tabs.active { page=&a.tab_content }
        if tab.workspace_tab!=nil {
            state.tabs[i]=tab.workspace_tab^
            capture_workspace_controls(&state.tabs[i],page)
            // Before preview, bookmarks already contain portable on-disk paths.
            if tab.refreshing || a.workspace_to_restore==nil { workspace_tab_paths(&paths,&state.tabs[i]) }
            continue
        }
        state.tabs[i]=capture_workspace_tab(a,i,&active_bookmark)
        workspace_tab_paths(&paths,&state.tabs[i])
    }
    workspace_expansions(&state,a,saving=true)
    data,err:=json.marshal(state,{pretty=true,use_enum_names=true})
    if err!=nil { return "Could not encode workspace state." }
    if len(data)>WORKSPACE_MAX_BYTES || len(state.tabs)>WORKSPACE_MAX_TABS ||
       len(data)>WORKSPACE_MAX_ITEMS && !workspace_arrays_fit(data) {
        return "Workspace too large to restore. Close some tabs and retry."
    }
    revision:=&a.persistence.workspace_revisions[int(a.explore_only)]
    if failure:=e.write_project_document(path,data,revision,owner=a.persistence.owner); failure!="" {
        return strings.clone(failure,allocator)
    }
    revision^=e.exploration_digest(data)
    a.persistence.workspace_reset=false
    a.persistence.workspace_source_skipped=false
    return ""
}

load_editor_workspace :: proc(a:^Editor) {
    a.workspace_to_restore=nil
    path:=editor_workspace_path(a)
    if a.protected_project || e.validate_plain_path(path)!="" { a.persistence.workspace_unreadable=true; return }
    context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
    file,err:=os.open(path)
    a.persistence.workspace_unreadable=err!=nil && err!=.Not_Exist
    if err==.Not_Exist { a.persistence.workspace_revisions[int(a.explore_only)]={} }
    if err!=nil { return }
    defer os.close(file)
    size,size_err:=os.file_size(file)
    if size_err!=nil || size<0 || size>WORKSPACE_MAX_BYTES { a.persistence.workspace_unreadable=true; return }
    data:=make([]u8,int(size),context.temp_allocator)
    n,read_err:=os.read_full(file,data)
    if read_err!=nil || n!=len(data) { a.persistence.workspace_unreadable=true; return }
    a.persistence.workspace_revisions[int(a.explore_only)]=e.exploration_digest(data)
    state:=new(Workspace_State)
    if !workspace_arrays_fit(data) ||
       json.unmarshal(data,state,spec=.JSON,flags={.Disallow_Integer_Wrap})!=nil ||
       state.version!=WORKSPACE_STATE_VERSION || len(state.tabs)==0 {
        a.persistence.workspace_reset=true
        return
    }
    a.persistence.workspace_reset=sanitize_workspace(state)
    stage_editor_workspace(a,state)
}

// Run synchronously before the first frame. Only catalog identities and the
// source/graph views they refer to wait for the validated index preview.
stage_editor_workspace :: proc(a:^Editor,state:^Workspace_State) {
    a.workspace_to_restore=state
    a.reset_label_width=state.reset_label_width
    workspace_expansions(state,a,saving=false)
    if state.left_width>0 && state.right_width>0 && state.bottom_height>0 {
        a.left_width=state.left_width; a.right_width=state.right_width; a.bottom_height=state.bottom_height
    }
    for page in Memory_Page {
        if share,ok:=state.memory_details[fmt.tprint(page)]; ok && share>0 && share<1 { a.memory_details_share[page]=share }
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
        initial:=saved.initial_navigation && workspace_can_start_navigation(&saved)
        if !initial { tab.workspace_tab=&saved }
        tab.content={
            initial_navigation=initial,
            view_mode=saved.mode,preferred_view_mode=saved.preferred_mode,catalog_selected_index= -1,
            group_by_file=saved.group_by_file,compact_packages=saved.compact_packages,relation_depth=clamp(saved.relation_depth,1,e.MAX_RELATION_DEPTH),
            relationship_filters=saved.relationship_filters,definition_links_enabled=saved.definition_links,
            source_side_tab=saved.source_side,source_tab=saved.source_pane,
        }
        // Older workspaces sometimes used the highlighted declaration for a file tab.
        if saved.map_kind==.None && saved.mode==.Source && saved.source_whole_file && saved.source_file!="" {
            saved.title=filepath.base(saved.source_file)
            saved.selection={kind=.Container,container_kind=.File,path=saved.source_file}
            saved.visual_code_unavailable=true
        }
        tab.title=strings.clone(saved.title,heap)
        tab.source_scroll=saved.source_scroll; tab.outline_scroll=saved.outline_scroll
        tab.has_source_selection=saved.source_file!="" || saved.selection.path!="" || saved.selection.entry_key!=""
        tab.symbol=Catalog_Tree_Kind.File
        if saved.mode==.Source && saved.selection.kind==.Container { tab.symbol=saved.selection.container_kind }
        #partial switch saved.map_kind {
        case .Overview: tab.map_kind=.Overview; tab.symbol=ui.Icon.BRAND
        case .Packages: tab.map_kind=.Packages; tab.symbol=Catalog_Tree_Kind.Directory
        case .MemoryOverview: tab.map_kind=.MemoryOverview; tab.symbol=ui.Icon.MEMORY
        case .State:
            tab.map_kind=.State; tab.symbol=ui.Icon.SEARCH; tab.workspace_tab=nil
            p:=new_state_page(); tab.state_page=p
            if saved.state_contracts { p.contracts=true; p.paused=true }
            else if key,ok:=saved.state_target.?; ok { set_state_key(p,key); p.paused=true }
            else { p.error="Select a field or global again to reopen this search." }
        }
        append(&a.tabs.items,tab)
    }
    if memory,ok:=state.memory.?; ok { restore_workspace_memory(a,memory) }
    activate_editor_tab(a,clamp(state.active_tab,0,len(a.tabs.items)-1))
    // Keep the saved Explorer expansion and camera on initial restore.
    a.catalog_reveal_workspace=false
    a.framed=true
}

restore_editor_workspace :: proc(a:^Editor) -> bool {
    if a.workspace_to_restore==nil { return false }
    a.workspace_to_restore=nil
    // Resolve only surviving bookmarks. The user may have selected, closed
    // or created tabs during discovery. Parked tabs outlive the index job.
    {
        context.allocator=mem.dynamic_arena_allocator(&a.session_arena)
        paths:=Workspace_Paths{root=a.root,catalog=a.catalog,resolved=make(map[string]string,context.temp_allocator)}
        for tab in a.tabs.items {
            saved:=tab.workspace_tab
            if saved==nil || tab.refreshing { continue }
            workspace_tab_paths(&paths,saved)
            if tab.map_kind!=.None || saved.mode==.Source && saved.source_whole_file { continue }
            if entry:=workspace_tab_entry(a,saved.selection); entry!=nil { tab.symbol=entry.kind }
        }
        a.persistence.workspace_source_skipped=paths.skipped
    }
    tab:=a.tabs.items[a.tabs.active]
    if tab.workspace_tab==nil { return false }
    install_workspace_tab(a,tab)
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

// Refresh and workspace reopen can follow edits. Only a unique symbol in
// the new outline can supply a token offset. Keep the file otherwise.
restore_procedure_position :: proc(a:^Editor,saved:^Workspace_Tab_State) {
    a.source_location={file=a.source_view_content.file}
    a.source_view_target_line=0
    a.source_outline.selected=0
    if saved.outline_symbol=="" { return }
    kind,known:=saved.outline_symbol_kind.?
    found:= -1
    for symbol,i in a.source_outline.symbols {
        if symbol.name!=saved.outline_symbol || known && symbol.catalog_kind!=kind { continue }
        if found>=0 { found= -1; break }
        found=i
    }
    if found<0 {
        a.status="Symbol missing or ambiguous. Showing its file."
        return
    }
    symbol:=&a.source_outline.symbols[found]
    a.source_outline.selected=found+1
    source_reveal_location(a,symbol.source)
    a.source_view_reset_scroll=symbol.source.line!=saved.source_target
}

restore_workspace_tab :: proc(a:^Editor,saved:^Workspace_Tab_State) {
    pane:=a.source_tab
    selection:=saved.selection
    if saved.mode==.Source && saved.source_whole_file {
        selection={kind=.Container,container_kind=.File,path=saved.source_file}
    }
    entry:=workspace_tab_entry(a,selection)
    if entry!=nil {
        // A restored Source tab outlives the worker that supplied this row.
        allocator:=mem.dynamic_arena_allocator(&a.session_arena)
        selection.entry_key=retain_bookmark(selection.entry_key,entry.key,allocator)
        file:=retain_bookmark(selection.entry_source.file,entry.source.file,allocator)
        selection.entry_source=entry.source; selection.entry_source.file=file
    }

    restored:=false
    if graph,ok:=saved.graph.?; ok {
        graph.catalog_selected_index=-1
        restored=restore_navigation(a,graph)
    }
    if !restored && saved.mode==.Relationships {
        // Keep this tab's projection and filters. The old selection, source
        // preview and camera belong to the unavailable neighborhood.
        a.view_mode=.Relationships
        forget_view_selection(a)
        set_catalog_selected_entry(a,nil)
        graph,has_graph:=saved.graph.?
        if !has_graph && entry!=nil { open_declaration_relationships(a,entry) }
        else if !has_graph { open_relations(a,.Import,keep_filters=true) }
        else if graph.kind==.Overview { open_overview(a) }
        else { open_relations(a,graph.relation_kind,keep_filters=true) }
        if has_graph { a.status="Relationship target missing or ambiguous. Showing the project map with your filters." }
        a.mode_views=saved.mode_views
        a.source_tab=pane
        return
    }
    set_catalog_selected_entry(a,entry)
    if restored {
        if selection.kind!=.None { retain_view_selection(a,selection) }
        if saved.source_location.file!="" {
            open_source(a,saved.source_location)
            if a.source_location.file=="" { a.persistence.workspace_source_skipped=true }
        }
    } else {
        a.view_mode=.Source
        file:=saved.source_file
        if saved.mode!=.Source || file=="" && selection.kind==.Declaration && entry!=nil { file=selection.entry_source.file }
        if selection.kind==.Declaration && entry==nil {
            // The old declaration vanished or became ambiguous. Keep only
            // its checked file, never an arbitrary row or stale mode target.
            selection={kind=.Container,container_kind=.File,path=file}
            saved.visual_code_unavailable=true
            a.status="Declaration no longer resolved. Showing its source file if available."
        }
        if file!="" {
            if saved.mode==.Source && !saved.source_whole_file && entry!=nil {
                set_source_view_content(a,source_content_for_entry(entry,a.persistence.owner))
            } else {
                location:=saved.source_location
                location.file=file
                open_source(a,location)
            }
            if !a.source_view_content.available { a.persistence.workspace_source_skipped=true }
            if e.markdown_path(file) { a.markdown_raw=saved.markdown_raw }
            a.source_view_reset_scroll=false
            kind,known:=saved.outline_symbol_kind.?
            procedure:=known && (kind==.Procedure || kind==.Foreign) && saved.outline_symbol!=""
            if saved.source_whole_file && (procedure || e.ld_source_path(file) || e.asm_source_path(file) || c_source_path(file) || e.c_source(a.catalog,file)!=nil) {
                restore_procedure_position(a,saved)
            } else {
                a.source_view_target_line=clamp(saved.source_target,0,a.source_view_content.last_line)
                if saved.outline_symbol!="" && a.source_view_target_line>0 {
                    a.source_outline.selected=source_outline_find(a.source_outline.symbols[:],saved.outline_symbol,a.source_view_target_line)+1
                }
            }
            a.source_outline.reset_scroll=false
        }
        a.source_view_selection=selection
        if selection.kind==.Container {
            a.explorer_selected_path=selection.path
            a.explorer_selected_kind=selection.container_kind
        }
    }
    a.visual_code_selection_unavailable=source_container_view(a) || saved.visual_code_unavailable || saved.mode!=.Source && !restored
    a.source_tab=pane
    a.source_scroll=saved.source_line
    a.navigation=saved.navigation
    a.mode_views=saved.mode_views
}


capture_workspace_memory :: proc(a:^Editor) -> Workspace_Memory_State {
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

restore_workspace_memory :: proc(a:^Editor,saved:Workspace_Memory_State) {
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
