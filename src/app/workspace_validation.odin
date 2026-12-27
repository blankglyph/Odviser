package main

import "core:encoding/json"
import "core:os"
import "core:reflect"
import e "../engine"
import ui "../ui"

// Even an empty JSON object reserves a complete tab (including three mode
// snapshots). Bound compact arrays before the typed decoder allocates them.
WORKSPACE_MAX_BYTES :: 64*1024*1024
WORKSPACE_MAX_TABS :: 1024
WORKSPACE_MAX_ITEMS :: 100_000

workspace_arrays_fit :: proc(data:[]u8) -> bool {
    tokenizer:=json.make_tokenizer(string(data),.JSON,true)
    arrays:[128]bool
    depth:=0
    tabs,items:=0,0
    for {
        token,err:=json.get_token(&tokenizer)
        if err==.EOF { return depth==0 }
        if err!=.None { return false }
        #partial switch token.kind {
        case .EOF: return depth==0
        case .Open_Brace,.Open_Bracket:
            if depth==len(arrays) { return false }
            arrays[depth]=token.kind==.Open_Bracket
            depth+=1
        case .Close_Brace,.Close_Bracket:
            if depth==0 { return false }
            depth-=1
        case .Comma:
            if depth==0 || !arrays[depth-1] { continue }
            if depth==2 { tabs+=1 }
            items+=1
            if tabs>=WORKSPACE_MAX_TABS || items>WORKSPACE_MAX_ITEMS { return false }
        }
    }
}

valid_workspace_scroll :: proc(scroll:ui.Vec2) -> bool {
    for x in scroll { if x<0 || x>1<<29 { return false } }
    return true
}

valid_workspace_point :: proc(point:e.Vec2) -> bool {
    // Leave room for zoom, translation and conversion to pixel coordinates.
    for x in point { if !(x>= -1e7 && x<=1e7) { return false } }
    return true
}

valid_workspace_source :: proc(s:e.Source_Location) -> bool {
    return s.line>=0 && s.line<=1<<24 && s.column>=0 && s.column<=1<<29 &&
           s.offset>=0 && s.offset<=int(max(i32)) && s.end_offset>=0 && s.end_offset<=int(max(i32)) &&
           (s.end_offset==0 || s.end_offset>=s.offset)
}

valid_workspace_selection :: proc(s:View_Selection) -> bool {
    return reflect.enum_value_has_name(s.kind) && reflect.enum_value_has_name(s.container_kind) &&
           valid_workspace_source(s.source) && valid_workspace_source(s.entry_source)
}

valid_workspace_filters :: proc(filters:Maybe(e.Relationship_Filter)) -> bool {
    f,ok:=filters.?
    return !ok || f<=e.ALL_RELATIONSHIP_CATEGORIES
}

valid_workspace_location :: proc(loc:^Nav_Location) -> bool {
    if !reflect.enum_value_has_name(loc.kind) || !reflect.enum_value_has_name(loc.relation_kind) ||
       !reflect.enum_value_has_name(loc.call_query.mode) || !valid_workspace_selection(loc.call_query.origin) ||
       !valid_workspace_selection(loc.call_query.target) || !valid_workspace_source(loc.call_site) ||
       !valid_workspace_source(loc.body_source) || !valid_workspace_source(loc.visual_code_root_source) ||
       !valid_workspace_point(loc.pan) || !(loc.zoom>=0.05 && loc.zoom<=2.5 || loc.zoom==0) { return false }
    if len(loc.recursive_nodes)>0 && loc.kind!=.Body { return false }
    for node in loc.recursive_nodes { if !valid_workspace_point(node.position) { return false } }
    // Row numbers belong to a single catalog. Resolve by identity on use.
    loc.catalog_selected_index= -1
    if loc.zoom==0 { loc.zoom=1 }
    return true
}

workspace_graph_matches :: proc(kind:Nav_View_Kind,mode:View_Mode) -> bool {
    relationships:=kind==.Relations || kind==.Overview || kind==.CallPath
    return mode==.Relationships if relationships else mode==.VisualCode
}

valid_workspace_history :: proc(history:[]Nav_Location) -> bool {
    for &loc in history { if !valid_workspace_location(&loc) { return false } }
    return true
}

valid_workspace_tab :: proc(tab:^Workspace_Tab_State) -> bool {
    if !reflect.enum_value_has_name(tab.mode) || !reflect.enum_value_has_name(tab.preferred_mode) ||
       !reflect.enum_value_has_name(tab.source_side) || !valid_workspace_selection(tab.selection) ||
       !valid_workspace_filters(tab.relationship_filters) ||
       tab.relation_depth<0 || tab.relation_depth>e.MAX_RELATION_DEPTH ||
       tab.source_pane<0 || tab.source_pane>DOCUMENTATION_TAB || !valid_workspace_source(tab.source_location) ||
       tab.source_line< -1 || tab.source_line>1<<24 || tab.source_target<0 || tab.source_target>1<<24 ||
       !valid_workspace_scroll(tab.source_scroll) || !valid_workspace_scroll(tab.outline_scroll) { return false }
    if tab.state_contracts && (tab.map_kind!=.State || tab.state_target!=nil) { return false }
    if tab.map_kind==.State {
        if tab.mode!=.Source || tab.graph!=nil { return false }
        if key,ok:=tab.state_target.?; ok && (key.file=="" || key.owner=="" || key.input<0 || key.input>0 && key.field=="" || os.is_absolute_path(key.file) || !workspace_relative_path(key.file)) { return false }
    } else if tab.state_target!=nil || tab.map_kind!=.None && tab.map_kind!=.Overview && tab.map_kind!=.Packages && tab.map_kind!=.MemoryOverview { return false }
    if kind,ok:=tab.outline_symbol_kind.?; ok && !reflect.enum_value_has_name(kind) { return false }
    if graph,ok:=tab.graph.?; ok {
        if !valid_workspace_location(&graph) || !workspace_graph_matches(graph.kind,tab.mode) { return false }
        tab.graph=graph
    }
    if !valid_workspace_history(tab.navigation[:]) { return false }
    for &view,i in tab.mode_views {
        if !valid_workspace_selection(view.selection) || !valid_workspace_scroll(view.source_scroll) ||
           view.source_identity.first_line<0 || view.source_identity.first_line>1<<24 ||
           view.source_identity.text_len<0 || view.source_identity.text_len>int(max(i32)) ||
           !valid_workspace_location(&view.location) || !valid_workspace_history(view.navigation[:]) { return false }
        if view.valid && View_Mode(i)!=.Source && !workspace_graph_matches(view.location.kind,View_Mode(i)) { return false }
    }
    return true
}

valid_workspace_list :: proc(section:Overview_Section,item:Workspace_Memory_List) -> bool {
    if !reflect.enum_value_has_name(item.group) || !reflect.enum_value_has_name(item.level) ||
       !reflect.enum_value_has_name(item.trace) || int(item.level)>=len(memory_hazard_names) ||
       item.scroll<0 || item.scroll>1<<29 || len(item.search)>=len(Memory_List_Filter{}.bytes) { return false }
    if section!=.Warnings && (item.level!=.All || item.trace!=.All) { return false }
    if section==.Borrows { return borrow_group_modes[memory_group_choice(section,item.group)]==item.group }
    return int(item.group)<len(memory_filter_labels(nil,section,.Grouping))
}

// Integer wrap checks protect storage width, not enum membership or UI
// invariants. Validate dormant bookmarks too, before staging any controls.
sanitize_workspace :: proc(state:^Workspace_State) -> (reset:bool) {
    if state.active_tab<0 || state.active_tab>=len(state.tabs) { state.active_tab=0; reset=true }
    for field in ([3]^string{&state.search,&state.package_filter,&state.tag_filter}) {
        if len(field^)>=len(Text_Buffer{}.bytes) { field^=""; reset=true }
    }
    if !valid_workspace_scroll(state.explorer_scroll) { state.explorer_scroll={}; reset=true }
    for width in ([4]^f32{&state.left_width,&state.right_width,&state.bottom_height,&state.graph_sidebar_width}) {
        if !(width^>=0 && width^<=65536) { width^=0; reset=true }
    }
    if state.reset_label_width<0 || state.reset_label_width>65536 { state.reset_label_width=0; reset=true }
    for _,&share in state.memory_details {
        if !(share>=0 && share<1) { share=0; reset=true }
    }
    for &tab in state.tabs {
        if !valid_workspace_tab(&tab) { tab={mode=.Source,preferred_mode=.Source}; reset=true }
    }
    if memory,ok:=state.memory.?; ok {
        if len(memory.resets)>=len(Text_Buffer{}.bytes) { memory.resets=""; reset=true }
        if len(memory.channels)>=len(Text_Buffer{}.bytes) { memory.channels=""; reset=true }
        if !reflect.enum_value_has_name(memory.page) { memory.page=.Overview; reset=true }
        if !reflect.enum_value_has_name(memory.section) { memory.section=.Warnings; reset=true }
        if !reflect.enum_value_has_name(memory.handoff_stage) { memory.handoff_stage=.Prepare; reset=true }
        for &item,section in memory.lists {
            if !valid_workspace_list(section,item) { item={}; reset=true }
        }
        state.memory=memory
    }
    return
}
