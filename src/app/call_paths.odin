package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import ui "../ui"

Call_Query :: struct {
    origin,target:View_Selection,
    mode:e.Call_Path_Mode,
    allocators:bool,
}

call_path_active :: proc(a:^Editor) -> bool {
    return relation_view(a) && strings.has_prefix(a.view_key,"relationships:path:")
}

// Edits above either endpoint can change its offset. Keep the new source
// identity in session storage so the next refresh can retire this catalog.
restore_call_query :: proc(a:^Editor,query:Call_Query) -> bool {
    current:=query
    for endpoint,i in ([2]^View_Selection{&current.origin,&current.target}) {
        if i==1 && query.mode!=.Between { break }
        entry:=relationship_target(a.catalog,endpoint.entry_key)
        if !e.call_path_procedure(entry) { return false }
        if entry.source!=endpoint.entry_source {
            endpoint^=own_view_selection(a,declaration_view_selection(entry))
        }
    }
    return open_call_query(a,current)
}

open_call_query :: proc(a:^Editor,query:Call_Query) -> bool {
    origin:=view_selection_entry(a,query.origin)
    target:=view_selection_entry(a,query.target)
    if !e.call_path_procedure(origin) || query.mode==.Between && !e.call_path_procedure(target) { return false }
    store_view(a)
    a.view_mode=.Relationships
    a.call_query=query; a.call_site=0
    a.relation_focus=query.origin.entry_key; a.relation_kind=.Call; a.relation_overview=false
    a.view_key=fmt.aprintf("relationships:path:v1:%v:%s:%s:%d:%s:%s:%d:%v:%v:%v",query.mode,
        origin.key,origin.source.file,origin.source.offset,query.target.entry_key,query.target.entry_source.file,query.target.entry_source.offset,
        a.include_dependencies,a.include_tests,a.show_inactive)
    clear(&a.selection); a.inspect_id=0; a.source_location={}; a.source_scroll=0; a.source_tab=0
    canvas_cache_invalidate(a)
    mem.dynamic_arena_free_all(&a.view_arena)
    {
        context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
        a.allocator_overlay={}
        idx:^e.Cleanup_Index
        if query.allocators && allocator_index_ready(a) {
            v:=&a.cleanup_review; idx=&v.index
            full:=&v.scope.full if v.scope.ready else &v.overview
            a.allocator_overlay.index=e.allocator_context_index(idx,full)
            a.allocator_overlay.generation=v.generation
            a.allocator_overlay.ready=true
        }
        a.call_map=e.call_path_map(a.catalog,query.mode,catalog_entry_index(a,origin),catalog_entry_index(a,target),projection_options(a),idx)
    }
    a.view=a.call_map.graph; a.viewing=true; a.scope=0
    a.explorer_selected_path=""; a.visual_code_selection_unavailable=false
    a.selected=a.view.nodes[0].id; a.selection[a.selected]=true
    forget_view_selection(a); set_catalog_selected_entry(a,origin)
    if !restore_projected_layout(a) { frame_relationship_view(a,origin.key) }
    if query.mode==.Between && !a.call_map.found { a.status="No directed path under the current filters." }
    else { a.status="Click a call arrow to inspect its exact Odin source." }
    return true
}

start_call_query :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if !e.call_path_procedure(entry) { return }
    if !call_path_active(a) {
        if a.view_mode!=.Relationships {
            remember_mode_view(a)
            clear_mode_interaction(a)
        } else {
            clear(&a.navigation)
            if relation_view(a) { append(&a.navigation,capture_navigation(a,&a.view)) }
        }
    }
    a.preferred_view_mode=.Relationships
    _=open_call_query(a,{origin=own_view_selection(a,declaration_view_selection(entry)),mode=.Outgoing,allocators=call_path_active(a) && a.call_query.allocators})
}

return_from_call_path :: proc(a:^Editor) {
    if len(a.navigation)>0 {
        previous:=pop(&a.navigation)
        if restore_navigation(a,previous) { return }
    }
    if origin:=view_selection_entry(a,a.call_query.origin); origin!=nil {
        open_relations(a,.Call,origin.key,keep_filters=true)
        select_relationship_focus(a,origin)
    }
}

selected_call_site :: proc(a:^Editor) -> (^e.Relation,^e.Catalog_Entry) {
    if !call_path_active(a) || a.catalog==nil || a.call_site==0 { return nil,nil }
    site,ok:=a.call_map.sites[a.call_site]; if !ok { return nil,nil }
    return &a.call_map.relations[site.relation],&a.catalog.entries[site.caller]
}

select_call_site :: proc(a:^Editor,id:e.Id) {
    if a.call_query.allocators {
        context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
        a.allocator_overlay.choices[a.call_map.sites[id].caller]=id
    }
    a.call_site=id; a.source_location={}; a.source_tab=0; a.source_scroll=0
    clear(&a.selection); a.selected=0; a.click_node=0; a.pending_click_node=0
    forget_view_selection(a)
    if site,caller:=selected_call_site(a); site!=nil {
        set_catalog_selected_entry(a,caller)
        set_status(a,"%s calls %s at %s:%d:%d",caller.name,site.label,site.source.file,site.source.line,site.source.column)
    }
}

allocator_reopen_path :: proc(a:^Editor,query:Call_Query) {
    selected,caller:=selected_call_site(a)
    source:e.Source_Location; target:string
    if selected!=nil { source=selected.source; target=selected.to_key }
    if !open_call_query(a,query) || caller==nil { return }
    for id,site in a.call_map.sites {
        rel:=a.call_map.relations[site.relation]
        if rel.source==source && rel.to_key==target { select_call_site(a,id); break }
    }
}

call_path_header :: proc(a:^Editor) {
    ctx:=&a.ui; query:=a.call_query
    if query.allocators {
        prepare_cleanup_review(a)
        if allocator_index_ready(a) && !allocator_overlay_ready(a) { allocator_reopen_path(a,query) }
    }
    ui.layout_row(ctx,[]i32{92,92,108,60,-1},24)
    for option in ([2]struct{label:string,mode:e.Call_Path_Mode}{{"Calls from",.Outgoing},{"Callers of",.Incoming}}) {
        if ui.action_button(ctx,option.label,true,query.mode==option.mode) {
            query.mode=option.mode; query.target={}; _=open_call_query(a,query)
        }
    }
    if button(ctx,"Find path to…") { text_set(&a.path_search,""); a.reset_path_search=true; a.popup=.PathTarget }
    if button(ctx,"Fit all") { frame_graph(a,false) }
    if button(ctx,"Back") {
        return_from_call_path(a)
        return
    }
    ui.layout_row(ctx,[]i32{158,-1},24)
    if .CHANGE in ui.checkbox(ctx,"Allocator context",&query.allocators) {
        if query.allocators { prepare_cleanup_review(a) }
        allocator_reopen_path(a,query)
    }
    origin:=a.view.nodes[0].name
    switch query.mode {
    case .Outgoing: ui.label(ctx,fmt.tprintf("Calls from %s",origin))
    case .Incoming: ui.label(ctx,fmt.tprintf("Callers of %s",origin))
    case .Between:
        target:=a.call_map.destination_name
        if a.call_map.found { ui.label(ctx,fmt.tprintf("%s → %s    ·    %d %s",origin,target,a.call_map.hops,"call" if a.call_map.hops==1 else "calls")) }
        else { ui.label(ctx,fmt.tprintf("%s → %s    ·    No directed path",origin,target)) }
    }
}

call_path_target_picker :: proc(a:^Editor) {
    ctx:=&a.ui
    if !call_path_active(a) || a.catalog==nil { close_popup(a); return }
    row(ctx,18); ui.caption(ctx,"Find a destination procedure")
    row(ctx,26); changed:=.CHANGE in ui.textbox(ctx,a.path_search.bytes[:],&a.path_search.length)
    cnt:=ui.get_container(ctx,"Destination procedures")
    if changed || a.reset_path_search { cnt.scroll={}; a.reset_path_search=false }
    row(ctx,-1); ui.begin_panel(ctx,"Destination procedures"); defer ui.end_panel(ctx)
    term:=text_get(&a.path_search)
    matches:=0
    for &entry,i in a.catalog.entries {
        if !e.call_path_procedure(&entry) || !catalog_visible(a,&entry) { continue }
        if term!="" && !e.fuzzy_match(term,fmt.tprintf("%s.%s %s",entry.package_name,entry.name,entry.source.file)) { continue }
        matches+=1
        row(ctx,34); rect:=ui.layout_next(ctx)
        if ui.intersection(ui.clip(ctx),rect).h<=0 { continue }
        relative,_:=e.relative_path(a.root,entry.source.file,context.temp_allocator)
        id:=ui.get_id(ctx,uintptr(i+1))
        hit:=ui.button_pressed(ctx,id,rect)
        ui.list_row_background(ctx,rect,false,ctx.focus_id==id)
        ui.draw_control_text(ctx,fmt.tprintf("%s.%s    %s:%d",entry.package_name,entry.name,relative,entry.source.line),rect,.TEXT)
        if hit {
            q:=a.call_query; q.target=own_view_selection(a,declaration_view_selection(&entry)); q.mode=.Between
            close_popup(a); _=open_call_query(a,q); return
        }
    }
    if matches==0 { row(ctx); ui.label(ctx,"No matching procedures under the current filters.") }
}
