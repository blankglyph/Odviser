package main

import "base:runtime"
import "core:hash"
import "core:mem"
import "core:strings"
import ui "../ui"

// Source text, its display lines and highlight spans live in reference-counted
// buffers. The current Source view, the opened file text and every Back/Forward
// entry hold references; a buffer is freed when the last one is released, so
// browsing many files no longer grows memory without bound.
Source_Buffer :: struct {
    arena:mem.Dynamic_Arena,
    refs:int,
    // A whole-file document shares the text of the file buffer that read it.
    parent:^Source_Buffer,
    markdown_layout:^ui.Markdown_Layout,
}

source_buffer_new :: proc(parent:^Source_Buffer=nil) -> ^Source_Buffer {
    heap:=runtime.heap_allocator()
    b:=new(Source_Buffer,heap)
    mem.dynamic_arena_init(&b.arena,heap,heap)
    b.refs=1; b.parent=source_buffer_retain(parent)
    return b
}

source_buffer_allocator :: proc(b:^Source_Buffer) -> mem.Allocator { return mem.dynamic_arena_allocator(&b.arena) }

source_buffer_retain :: proc(b:^Source_Buffer) -> ^Source_Buffer {
    if b!=nil { b.refs+=1 }
    return b
}

source_buffer_release :: proc(slot:^^Source_Buffer) {
    b:=slot^; slot^=nil
    for b!=nil {
        assert(b.refs>0,"Source buffer released more often than retained")
        b.refs-=1
        if b.refs>0 { return }
        parent:=b.parent
        if b.markdown_layout!=nil {
            when EXTENDED_MERMAID { release_document_diagrams(b.markdown_layout) }
            ui.markdown_layout_destroy(b.markdown_layout)
        }
        destroy_arena(&b.arena)
        free(b,runtime.heap_allocator())
        b=parent // Drop the reference this buffer held on its text owner.
    }
}

// Replace a held reference with another, retaining before releasing so passing
// the same buffer is safe.
source_buffer_assign :: proc(slot:^^Source_Buffer,b:^Source_Buffer) {
    next:=source_buffer_retain(b)
    source_buffer_release(slot)
    slot^=next
}

// True when text points inside the bytes of s.
source_text_within :: proc(s,text:string) -> bool {
    if len(text)==0 || len(s)==0 { return false }
    start,item:=uintptr(raw_data(s)),uintptr(raw_data(text))
    return item>=start && item+uintptr(len(text))<=start+uintptr(len(s))
}

clear_source_text :: proc(a:^Editor_Tab_Content) {
    a.source_text=""
    source_buffer_release(&a.source_text_buffer)
}

// Live and parked tabs own the same references to Source buffers.
release_source_state :: proc(a:^Editor_Tab_Content) {
    source_history_clear(&a.source_history)
    clear_source_text(a)
    a.source_document={}
    source_buffer_release(&a.source_document_buffer)
}

Source_Identity :: struct {
    file:string,
    first_line,text_len:int,
    text_hash:u64,
}

source_identity :: proc(a:^Editor,content:Source_Content) -> Source_Identity {
    session:=mem.dynamic_arena_allocator(&a.session_arena)
    return {file=strings.clone(content.file,session),first_line=content.first_line,text_len=len(content.text),text_hash=hash.fnv64a(transmute([]u8)content.text)}
}

source_identity_matches :: proc(id:Source_Identity,content:Source_Content) -> bool {
    return id.file==content.file && id.first_line==content.first_line && id.text_len==len(content.text) && id.text_hash==hash.fnv64a(transmute([]u8)content.text)
}
