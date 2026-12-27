package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import e "../engine"

Source_Side_Tab :: enum { Outline, Inspector }
Source_Outline_Symbol :: struct {
    name, detail, kind, display:string,
    catalog_kind:e.Catalog_Kind,
    source:e.Source_Location,
    parent, child_count:int,
    collapsed:bool,
}
Source_Outline :: struct {
    arena:mem.Dynamic_Arena,
    initialized:bool,
    symbols:[dynamic]Source_Outline_Symbol,
    error:string,
    selected:int, // One-based row identity; zero means no jump yet.
    reset_scroll,excluded,show_bindings:bool,
}

// Parse the displayed file, independently of Explorer filters and the catalog's
// lifetime. A file changed since indexing must still have correct jump targets.
source_outline_symbols :: proc(content:Source_Content,allocator:mem.Allocator) -> (symbols:[dynamic]Source_Outline_Symbol,err:string) {
    if !content.available || !content.whole_file { return }
    previous:=context.allocator; context.allocator=allocator; defer { context.allocator=previous }
    file,parse_error:=e.parse_source_file(content.file,content.text)
    if file==nil { return symbols,parse_error }
    catalog:e.Catalog; config:e.Config
    state:=e.Index_State{catalog=&catalog,config=&config}
    for declaration in file.decls { e.index_declaration(&state,file,declaration) }
    for item in file.imports {
        path,ok:=e.strconv_unquote(item.relpath.text); if !ok { path=item.relpath.text }
        append(&catalog.entries,e.Catalog_Entry{name=e.import_effective_alias(item.name.text,path),kind=.Import,signature=path,source=e.location(item),file=file})
    }
    slice.sort_by(catalog.entries[:],proc(a,b:e.Catalog_Entry)->bool {
        if a.source.offset!=b.source.offset { return a.source.offset<b.source.offset }
        return a.name<b.name
    })
    for &entry in catalog.entries {
        kind:=fmt.aprintf("%v",entry.kind); if entry.kind==.Global { kind="Variable" }
        description:e.Type_Description
        if entry.kind==.Type { description=e.describe_type(&entry); kind=description.kind }
        root:=len(symbols)
        append(&symbols,Source_Outline_Symbol{name=entry.name,kind=kind,catalog_kind=entry.kind,detail=entry.signature,source=entry.source,parent= -1})
        if entry.kind!=.Type { continue }
        // Include actual named fields, enum members and union variants. Alias,
        // map and procedure-type descriptions contain synthetic editing rows.
        if kind!="Struct" && kind!="Raw Union" && kind!="Enum" && kind!="Union" && kind!="Bit Field" { continue }
        for member in description.members {
            source:=member.name_source; name:=member.name; detail:=member.type_name; member_kind:="Member"
            member_catalog_kind:=e.Catalog_Kind.Global
            if kind=="Union" { source=member.type_source; name=member.type_name; member_kind="Variant"; member_catalog_kind=.Type; detail="" }
            if kind=="Enum" { member_kind="Enum member"; member_catalog_kind=.Constant; detail=member.value }
            if name=="" || source.end_offset<=source.offset { continue }
            append(&symbols,Source_Outline_Symbol{name=name,kind=member_kind,catalog_kind=member_catalog_kind,detail=detail,source=source,parent=root})
            symbols[root].child_count+=1
        }
        symbols[root].collapsed=symbols[root].child_count>0
    }
    return symbols,parse_error
}

destroy_source_outline :: proc(outline:^Source_Outline) {
    if outline.initialized { mem.dynamic_arena_destroy(&outline.arena) }
    outline^={}
}

source_outline_rebuild :: proc(a:^Editor) {
    outline:=&a.source_outline
    if outline.initialized { mem.dynamic_arena_free_all(&outline.arena) }
    outline.show_bindings=false; outline.symbols=nil; outline.error=""; outline.selected=0; outline.reset_scroll=true
    outline.excluded=editor_source_exclusion(a,a.source_view_content.file)!=.None
    if outline.excluded { outline.error="This file is excluded from analysis."; return }
    if !a.source_view_content.available || !a.source_view_content.whole_file { return }
    if a.awaiting_index && a.catalog==nil { outline.error="Symbols will appear when indexing finishes."; return }
    started:=profile_navigation_work_start(a)
    defer profile_navigation_work_end(a,.Source_Outline,started)
    if !outline.initialized {
        allocator:=runtime.default_context().allocator
        mem.dynamic_arena_init(&outline.arena,block_allocator=allocator,array_allocator=allocator); outline.initialized=true
    }
    content:=a.source_view_content
    if e.markdown_path(content.file) {
        markdown_outline(a,mem.dynamic_arena_allocator(&outline.arena))
        return
    }
    if e.ld_source_path(content.file) {
        outline.symbols,outline.error=ld_outline_symbols(a.catalog,e.ld_source(a.catalog,content.file),content.text,mem.dynamic_arena_allocator(&outline.arena))
        return
    }
    if e.asm_source_path(content.file) {
        outline.symbols,outline.error=asm_outline_symbols(a.catalog,e.asm_source(a.catalog,content.file),content.text,mem.dynamic_arena_allocator(&outline.arena))
        return
    }
    if src:=e.c_source(a.catalog,content.file); src!=nil || c_source_path(content.file) {
        outline.symbols,outline.error=c_outline_symbols(a.catalog,src,content.text,mem.dynamic_arena_allocator(&outline.arena))
        return
    }
    outline.symbols,outline.error=source_outline_symbols(a.source_view_content,mem.dynamic_arena_allocator(&outline.arena))
}

source_outline_set_all_collapsed :: proc(outline:^Source_Outline,collapsed:bool) {
    for &symbol in outline.symbols {
        if symbol.child_count>0 { symbol.collapsed=collapsed }
    }
}

source_outline_visible :: proc(outline:^Source_Outline) -> [dynamic]int {
    rows:=make([dynamic]int,allocator=context.temp_allocator)
    for symbol,index in outline.symbols {
        hidden:=false
        for parent:=symbol.parent; parent>=0; parent=outline.symbols[parent].parent {
            if outline.symbols[parent].collapsed { hidden=true; break }
        }
        if hidden { continue }
        append(&rows,index)
    }
    return rows
}

show_entire_source_file :: proc(a:^Editor) {
    content:=a.source_view_content
    name:=strings.clone(content.title,context.temp_allocator)
    open_source(a,{file=content.file,line=content.first_line})
    if !a.source_view_content.whole_file { return }
    index:=source_outline_find(a.source_outline.symbols[:],name,content.first_line)
    if index>=0 { source_outline_jump(a,index,reveal=false) }
}

source_outline_jump :: proc(a:^Editor,index:int,reveal:=true) {
    if a.view_mode!=.Source || !a.source_view_content.whole_file || index<0 || index>=len(a.source_outline.symbols) { return }
    symbol:=&a.source_outline.symbols[index]
    // Retain the full file and its selection identity. This is navigation
    // within Source, so selecting a symbol must not open a declaration fragment.
    a.source_outline.show_bindings=false
    a.source_outline.selected=index+1
    if !reveal {
        a.source_view_target_line=symbol.source.line
        if symbol.parent>=0 { a.source_outline.symbols[symbol.parent].collapsed=false }
        return
    }
    if e.markdown_path(symbol.source.file) {
        for parent:=symbol.parent; parent>=0; parent=a.source_outline.symbols[parent].parent {
            a.source_outline.symbols[parent].collapsed=false
        }
        a.source_view_target_line=symbol.source.line
        a.source_view_start_line=symbol.source.line-1
        a.source_view_reset_scroll=true
        a.source_location=symbol.source
        source_preview(a,a.source_view_start_line)
    } else if e.ld_source_path(symbol.source.file) || e.asm_source_path(symbol.source.file) || e.c_source(a.catalog,symbol.source.file)!=nil {
        source_reveal_location(a,symbol.source)
    } else {
        source_memory_focus(a,symbol.source.offset)
        a.source_view_target_line=source_line_at_offset(a.source_view_content.text,symbol.source.offset)
        a.source_view_start_line=max(0,a.source_view_target_line-a.source_view_content.first_line-3)
        a.source_view_reset_scroll=true
    }
    set_status(a,"Source: %s / line %d",symbol.name,a.source_view_target_line)
}

source_outline_find :: proc(symbols:[]Source_Outline_Symbol,name:string,line:=0) -> int {
    for symbol,index in symbols { if symbol.name==name && (line<=0 || symbol.source.line==line) { return index } }
    return -1
}
