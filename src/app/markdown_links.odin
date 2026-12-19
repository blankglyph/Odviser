package main

import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:unicode"
import e "../engine"

// Resolve only project documents and recognized source files. Never launch a
// URL handler, fetch assets, follow symlinks or open arbitrary local files.
markdown_destination :: proc(a:^Editor,target:string) -> (file,anchor:string) {
    context.allocator=context.temp_allocator
    path:=strings.trim_space(target)
    if hash:=strings.index_byte(path,'#'); hash>=0 { anchor=path[hash+1:]; path=path[:hash] }
    decoded,ok:=net.percent_decode(path)
    if !ok || strings.contains_any(decoded,":\\\x00") || os.is_absolute_path(decoded) { return "","" }
    fragment,valid:=net.percent_decode(anchor)
    if !valid { return "","" }
    current:=a.source_view_content.file
    if decoded=="" { return current,fragment }
    candidate:=e.absolute_path(e.join_path(filepath.dir(current),decoded))
    if !e.path_is_within(a.root,candidate) { return "","" }
    if e.markdown_path(candidate) {
        for doc in a.markdown_paths { if same_path(doc,candidate) { return doc,fragment } }
    } else if c:=a.catalog; c!=nil {
        if e.c_source(c,candidate)!=nil || e.asm_source(c,candidate)!=nil || e.ld_source(c,candidate)!=nil {
            return candidate,fragment
        }
        for src in c.files { if src!=nil && same_path(src.fullpath,candidate) { return src.fullpath,fragment } }
    }
    return "",""
}

markdown_anchor :: proc(heading:string) -> string {
    b:=strings.builder_make(context.temp_allocator)
    for ch in heading {
        if ch==' ' { strings.write_byte(&b,'-') }
        else if unicode.is_letter(ch) || unicode.is_number(ch) || ch=='-' || ch=='_' {
            strings.write_rune(&b,unicode.to_lower(ch))
        }
    }
    return strings.to_string(b)
}

follow_markdown_link :: proc(a:^Editor,target:string,new_tab:bool) {
    file,anchor:=markdown_destination(a,target)
    if file=="" { a.status="Only links to project documents and source files can be opened."; return }
    if new_tab || !same_path(file,a.source_view_content.file) {
        buffer:=source_buffer_new()
        data,err:=read_navigation_source(file,source_buffer_allocator(buffer),a.persistence.owner)
        if err!="" { source_buffer_release(&buffer); a.status=err; return }
        install_source_file(a,{file=file,line=1},buffer,data,new_tab)
        a.catalog_reveal_workspace=true
    }
    if anchor=="" {
        a.source_view_start_line=0; a.source_view_target_line=0; a.source_view_reset_scroll=true
        a.source_outline.selected=0
        return
    }
    if e.markdown_path(file) {
        for symbol,i in a.source_outline.symbols {
            if strings.equal_fold(markdown_anchor(symbol.name),anchor) { source_outline_jump(a,i); return }
        }
    }
    if strings.has_prefix(anchor,"L") {
        if line,ok:=strconv.parse_int(anchor[1:]); ok && line>=1 && line<=a.source_view_content.last_line {
            source_reveal_location(a,{file=file,line=line},false)
            return
        }
    }
    a.status="Link target was not found in this file."
}
