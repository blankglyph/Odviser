package main

import "base:runtime"
import e "../engine"
import ui "../ui"

// A displayed document. Its strings and spans live in a.source_document_buffer
// (see source_store.odin). History entries share the buffer by reference so
// revisiting a large file doesn't copy or tokenize it again.
Source_Document :: struct {
    source_view_content:Source_Content,
    markdown:ui.Markdown_Document,
    markdown_raw,awaiting_index:bool,
    source_view_lines:[]string,
    source_view_highlights:[][]Source_Highlight_Span,
}

Source_Position :: struct {
    document:Source_Document,
    selection:View_Selection,
    scroll:ui.Vec2,
    target_line,outline_symbol:int,
    source_location:e.Source_Location,
    source_text:string,
    visual_code_unavailable:bool,
    // References keeping document and source_text alive while this entry exists.
    document_buffer,text_buffer:^Source_Buffer,
}

// Back/Forward keeps a bounded trail; the oldest entries release their text.
SOURCE_HISTORY_LIMIT :: 64

Source_History :: struct {
    entries:[dynamic]Source_Position,
    index:int,
}

source_position_release :: proc(p:^Source_Position) {
    source_buffer_release(&p.document_buffer); source_buffer_release(&p.text_buffer)
}

source_history_clear :: proc(history:^Source_History) {
    for &p in history.entries { source_position_release(&p) }
    clear(&history.entries)
    history.index=0
}

source_history_at_current :: proc(a:^Editor) -> bool {
    h:=&a.source_history
    if len(h.entries)==0 { return false }
    p:=&h.entries[h.index]
    if p.selection!=a.source_view_selection || p.target_line!=a.source_view_target_line || p.source_location!=a.source_location { return false }
    return raw_data(p.document.source_view_lines)==raw_data(a.source_view_lines) ||
           p.document.source_view_content==a.source_view_content
}

source_history_buttons :: proc(a:^Editor) -> int {
    history:=&a.source_history
    current:=source_history_at_current(a)
    back:=ui.action_button(&a.ui,"Back",current && history.index>0)
    forward:=ui.action_button(&a.ui,"Forward",current && history.index+1<len(history.entries))
    if back { return -1 }
    if forward { return 1 }
    return 0
}

source_history_record :: proc(a:^Editor,scroll:ui.Vec2) {
    if !a.source_view_content.available && a.source_view_selection.kind!=.Container { return }
    h:=&a.source_history
    position:=Source_Position{
        document=a.source_document,selection=a.source_view_selection,scroll=scroll,
        target_line=a.source_view_target_line,outline_symbol=a.source_outline.selected,
        source_location=a.source_location,source_text=a.source_text,
        visual_code_unavailable=a.visual_code_selection_unavailable,
        document_buffer=source_buffer_retain(a.source_document_buffer),
        text_buffer=source_buffer_retain(a.source_text_buffer),
    }
    if source_history_at_current(a) {
        source_position_release(&h.entries[h.index]); h.entries[h.index]=position; return
    }
    if len(h.entries)>0 {
        for i in h.index+1..<len(h.entries) { source_position_release(&h.entries[i]) }
        resize(&h.entries,h.index+1)
    }
    if len(h.entries)>=SOURCE_HISTORY_LIMIT { source_position_release(&h.entries[0]); ordered_remove(&h.entries,0) }
    h.index=len(h.entries)
    if h.entries.allocator.procedure==nil { h.entries=make([dynamic]Source_Position,runtime.heap_allocator()) }
    append(&h.entries,position)
}

// Called outside the header window so the container ID identifies the actual
// Source viewport. Its scroll can include a wheel event from the last frame.
source_history_move :: proc(a:^Editor,step:int) {
    h:=&a.source_history
    index:=h.index+step
    if index<0 || index>=len(h.entries) || !source_history_at_current(a) { return }
    cnt:=ui.get_container(&a.ui,"Source view")
    h.entries[h.index].scroll=cnt.scroll
    h.index=index
    p:=h.entries[index]
    if raw_data(a.source_view_lines)!=raw_data(p.document.source_view_lines) {
        a.source_document=p.document
        source_buffer_assign(&a.source_document_buffer,p.document_buffer)
        a.source_view_measured=false; a.source_view_width=0
        a.source_find.dirty=true
        a.source_links.ready=false
        source_outline_rebuild(a)
    }
    a.markdown_raw=p.document.markdown_raw
    a.source_view_selection=p.selection
    a.source_memory={}
    forget_view_selection(a)
    set_catalog_selected_entry(a,view_selection_entry(a,p.selection))
    a.explorer_selected_path=""
    if p.selection.kind==.Container { a.explorer_selected_path=p.selection.path; a.explorer_selected_kind=p.selection.container_kind }
    a.visual_code_selection_unavailable=p.visual_code_unavailable
    a.source_location=p.source_location; a.source_text=p.source_text
    source_buffer_assign(&a.source_text_buffer,p.text_buffer)
    refresh_preview_source(a)
    a.source_scroll=max(0,p.source_location.line-1)
    a.source_outline.selected=p.outline_symbol
    a.source_view_target_line=p.target_line
    a.source_view_reset_scroll=false; a.source_view_reveal_offset=0
    if a.ui.autoscroll.target==cnt { a.ui.autoscroll={} }
    cnt.scroll=p.scroll
    a.catalog_reveal_workspace=true
}
