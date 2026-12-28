package main

import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import e "../engine"

// Content borrows the indexed source or the frame's temporary allocator.
// Persistent Source views clone these strings before replacing a graph arena.
Source_Content :: struct {
    file, title, text: string,
    first_line, last_line, first_offset: int,
    available, whole_file: bool,
    declaration_kind:Maybe(e.Catalog_Kind),
}

source_line_at_offset :: proc(text:string,offset:int) -> int {
    line:=1
    for byte in text[:clamp(offset,0,len(text))] { if byte=='\n' { line+=1 } }
    return line
}

source_content_for_location :: proc(file,text:string,location:e.Source_Location,whole_file:=false) -> Source_Content {
    result:=Source_Content{file=file,title=filepath.base(file),first_line=1,available=true}
    if whole_file {
        result.text=text; result.last_line=source_line_at_offset(text,len(text)); result.whole_file=true
        return result
    }
    start,end:=clamp(location.offset,0,len(text)),clamp(location.end_offset,0,len(text))
    if end<=start {
        // Diagnostics and incomplete parser locations may contain only a line.
        // Show that original line rather than a reconstructed node value.
        target:=max(1,location.line); start=0; line:=1
        for byte,index in text {
            if line==target { break }
            if byte=='\n' { line+=1; start=index+1 }
        }
        if line!=target { return Source_Content{} }
        end=start
        for end<len(text) && text[end]!='\n' { end+=1 }
    }
    result.text=text[start:end]
    result.first_offset=start
    result.first_line=source_line_at_offset(text,start)
    result.last_line=result.first_line+strings.count(result.text,"\n")
    return result
}

// Only disk-backed navigation crosses this boundary. Catalog excerpts and
// Back/Forward use the bytes they already own, including during rendering.
read_navigation_source :: proc(file:string,allocator:mem.Allocator,owner:=e.Project_Root{}) -> ([]u8,string) {
    context.allocator=context.temp_allocator
    unavailable :: "Cannot read source file"
    changed :: "Source path changed or redirected. Refresh the project and retry."
    if file=="" || strings.contains(file,"\x00") { return nil,unavailable }
    path:=e.absolute_path(file)
    if failure:=e.validate_plain_path(path); failure!="" { return nil,failure }
    if owner.handle!={} && !e.project_root_current(owner) { return nil,e.ROOT_CHANGED }
    before,stat_err:=os.lstat(path,context.temp_allocator)
    if stat_err!=nil || before.type!=.Regular { return nil,unavailable }
    handle,open_err:=os.open(path)
    if open_err!=nil { return nil,unavailable }
    defer os.close(handle)
    info,err:=os.fstat(handle,context.temp_allocator)
    if err!=nil || info.type!=.Regular { return nil,unavailable }
    when ODIN_OS==.Windows {
        // fstat obtains the resolved name from the open handle. Windows
        // returns UNC paths with the extended prefix stripped by core:os.
        actual:=info.fullpath
        if strings.has_prefix(actual,"UNC\\") { actual=e.cat("\\\\",actual[4:]) }
        if !navigation_path_matches(path,actual) { return nil,changed }
    } else {
        if before.device!=info.device || before.inode!=info.inode || e.validate_plain_path(path)!="" { return nil,changed }
    }
    data,read_err:=os.read_entire_file(handle,allocator)
    if read_err!=nil { return nil,unavailable }
    return data,""
}

source_content_for_file :: proc(file:string,owner:=e.Project_Root{}) -> Source_Content {
    data,err:=read_navigation_source(file,context.temp_allocator,owner)
    if err!="" { return {} }
    return source_content_for_location(file,string(data),{},true)
}

source_content_for_entry :: proc(entry:^e.Catalog_Entry,owner:=e.Project_Root{}) -> Source_Content {
    if entry==nil { return {} }
    file:=entry.source.file
    text:string
    if entry.file!=nil {
        if file=="" { file=entry.file.fullpath }
        text=entry.file.src
    } else {
        content:=source_content_for_file(file,owner)
        if !content.available { return {} }
        text=content.text
    }
    if file=="" { return {} }
    result:=source_content_for_location(file,text,entry.source)
    result.title=entry.name; result.declaration_kind=entry.kind
    return result
}

source_content_for_node :: proc(a:^Editor,node:^e.Node) -> Source_Content {
    if node==nil || node.source.file=="" { return {} }
    file:=node.source.file
    text:string; indexed:=false
    if a.catalog!=nil {
        for entry in a.catalog.entries {
            if entry.file!=nil && entry.file.fullpath==file {
                text=entry.file.src; indexed=true; break
            }
        }
    }
    if !indexed {
        content:=source_content_for_file(file,a.persistence.owner)
        if !content.available { return {} }
        text=content.text
    }
    result:=source_content_for_location(file,text,node.source)
    result.title=node.name
    return result
}

selected_source_content :: proc(a:^Editor) -> Source_Content {
    if a.view_mode==.Source { return a.source_view_content }
    if site,owner:=selected_call_site(a); site!=nil && owner.file!=nil {
        return source_content_for_location(site.source.file,owner.file.src,site.source)
    }
    if a.source_location.file!="" {
        return source_content_for_location(a.source_location.file,a.source_text,a.source_location,true)
    }
    graph:=current_graph(a)
    if graph!=nil {
        if node:=e.node_by_id(graph,a.selected); node!=nil && node.source.file!="" {
            content:=source_content_for_node(a,node)
            if content.available { return content }
        }
    }
    if entry:=selected_catalog_entry(a); entry!=nil {
        content:=source_content_for_entry(entry,a.persistence.owner)
        if content.available { return content }
    }
    if len(a.files)>0 {
        file:=&a.files[0]
        if graph!=nil {
            for &candidate in a.files {
                for mapping in candidate.mappings {
                    if mapping.graph==graph.id { file=&candidate; break }
                }
            }
        }
        return source_content_for_location(file.path,file.content,{},true)
    }
    return {}
}
