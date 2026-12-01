package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"

Type_View_Row :: struct { name,type_name,value:Text_Buffer }
Type_View_State :: struct {
    key,original,error:string,
    description:e.Type_Description,
    name:Text_Buffer,
    rows:[]Type_View_Row,
}

type_root_view :: proc(a:^Editor) -> bool { return a.view_mode==.VisualCode && a.viewing && strings.has_prefix(a.view_key,"type-root:") }

open_visual_code_declaration :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if entry!=nil && entry.kind==.Import { open_import_root(a,entry) }
    else if entry!=nil && entry.kind==.Type { open_type_root(a,entry) }
    else {
        open_procedure_root(a,entry)
        if entry!=nil && entry.kind==.Procedure && (entry.body!=nil || a.catalog!=nil && a.catalog.syntax_pending || explorer_authored_graph(a,entry)!=0) {
            // Keep the signature card as the parent when entering from the Explorer.
            enter_source_procedure(a,current_graph(a),entry)
            if !a.viewing { frame_graph(a,false) }
        }
    }
}

load_type_view :: proc(a:^Editor,entry:^e.Catalog_Entry,reset:=false) {
    if !e.ensure_entry_syntax(a.catalog,entry) { return }
    if entry==nil || entry.file==nil { a.type_view={}; return }
    if !reset && a.type_view.key==entry.key && a.type_view.description.source==entry.source && a.type_view.original==entry.file.src { return }
    allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    old:=context.allocator; context.allocator=allocator; defer { context.allocator=old }
    state:=Type_View_State{key=strings.clone(entry.key),original=strings.clone(entry.file.src),description=e.describe_type(entry)}
    state.description.name=strings.clone(state.description.name)
    state.description.detail=strings.clone(state.description.detail)
    state.description.source.file=strings.clone(entry.source.file)
    state.description.name_source.file=state.description.source.file
    state.rows=make([]Type_View_Row,len(state.description.members))
    text_set(&state.name,entry.name)
    for &member,index in state.description.members {
        member.name=strings.clone(member.name); member.type_name=strings.clone(member.type_name); member.value=strings.clone(member.value)
        member.name_source.file=state.description.source.file; member.type_source.file=state.description.source.file; member.value_source.file=state.description.source.file
        text_set(&state.rows[index].name,member.name); text_set(&state.rows[index].type_name,member.type_name); text_set(&state.rows[index].value,member.value)
    }
    a.type_view=state
}

open_type_root :: proc(a:^Editor,entry:^e.Catalog_Entry,keep_navigation:=false) {
    if entry==nil || entry.kind!=.Type || a.view_mode!=.VisualCode { return }
    if wait_for_catalog_syntax(a,entry,keep_navigation) { return }
    store_view(a); forget_view_selection(a)
    if !keep_navigation { clear(&a.navigation) }
    load_type_view(a,entry)
    a.visual_code_selection_unavailable=false; a.body_entry_key=""; a.body_source={}; a.relation_focus=""; a.relation_overview=false
    a.visual_code_root_key=strings.clone(entry.key); a.visual_code_root_source=entry.source; a.visual_code_root_source.file=strings.clone(entry.source.file)
    relative,_:=e.relative_path(a.root,entry.source.file)
    a.view_key=fmt.aprintf("type-root:v1:%s::%s:%d",relative,entry.name,entry.source.offset)
    set_catalog_selected_entry(a,entry)
    mem.dynamic_arena_free_all(&a.view_arena)
    old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.view=e.type_definition_projection(entry,&a.type_view.description)
    context.allocator=old
    a.viewing=true; a.scope=a.view.root_scope; a.selected=0; a.inspect_id=0; clear(&a.selection)
    a.source_location={}; a.source_scroll=0; a.source_tab=0
    if len(a.view.nodes)>0 { a.selected=a.view.nodes[0].id; a.selection[a.selected]=true }
    if !restore_projected_layout(a) { frame_graph(a,false); a.view.zoom=min(1,a.view.zoom) }
    if explorer_write_error(a,entry.source.file)=="" { set_status(a,"%s definition: edit its name and members, then Apply.",a.type_view.description.kind) }
    else { set_status(a,"Read-only %s definition.",a.type_view.description.kind) }
}

type_view_apply :: proc(a:^Editor) -> bool {
    state:=&a.type_view
    entry:=visual_code_entry_identity(a,state.key,state.description.source,.Type)
    if entry==nil { state.error="Refresh and select this type again before editing."; return false }
    if err:=explorer_write_error(a,entry.source.file); err!="" { state.error=err; return false }
    name:=text_get(&state.name)
    if e.type_name_collision(a.catalog,entry,name) { state.error="A declaration with that name already exists in this package."; return false }
    members:=make([]e.Type_Member,len(state.rows),context.temp_allocator)
    managed:=e.project_type_for_entry(&a.project,a.root,entry)
    for &row,index in state.rows {
        members[index]=state.description.members[index]
        members[index].name=text_get(&row.name); members[index].type_name=text_get(&row.type_name); members[index].value=text_get(&row.value)
        // Preserve full source strings that exceed the general edit buffer.
        if len(state.description.members[index].type_name)>=len(row.type_name.bytes) { members[index].type_name=state.description.members[index].type_name }
        if len(state.description.members[index].value)>=len(row.value.bytes) { members[index].value=state.description.members[index].value }
        if managed!=nil && (members[index].value!="" || members[index].type_name!="" && !e.safe_type(members[index].type_name)) { state.error="This generated type requires simple member types and unassigned enum values."; return false }
    }
    updated,err:=e.edited_type_source(state.original,&state.description,name,members)
    if err!="" { state.error=err; return false }
    if updated==state.original { state.error=""; a.status="Type definition is unchanged."; return true }
    if managed!=nil { checkpoint(a) }
    if err=e.save_type_source(a.local_root,a.root,entry.source.file,state.original,updated,&a.project); err!="" { state.error=err; return false }
    if managed!=nil {
        managed.name=strings.clone(name)
        if managed.kind==.Struct { for member,index in members { managed.fields[index].name=strings.clone(member.name); managed.fields[index].type_name=strings.clone(member.type_name) } }
        else { for member,index in members { managed.values[index]=strings.clone(member.name) } }
    }
    a.dirty=true; reindex_declaration_view(a,.Type,entry.source.file,name)
    return true
}
