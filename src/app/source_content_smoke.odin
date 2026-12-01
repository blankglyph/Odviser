package main

import "core:strings"
import e "../engine"

source_content_smoke_checks :: proc() {
    text:="package sample\r\n\r\ncount :: 3\r\nworker :: proc() {\r\n    value := \"héllo\"\r\n}\r\n"
    file:=source_content_for_location("sample.odin",text,{},true)
    smoke_expect(file.available && file.text==text && file.first_line==1 && file.last_line==7,"Whole source keeps original text and starts at file line one")
    start:=strings.index(text,"worker ::")
    end:=strings.index(text,"}\r\n")+1
    declaration:=source_content_for_location("sample.odin",text,e.Source_Location{offset=start,end_offset=end,line=4})
    smoke_expect(declaration.available && declaration.first_line==4 && declaration.last_line==6,"Declaration line numbers correspond to its original file")
    smoke_expect(declaration.text==text[start:end] && strings.contains(declaration.text,"worker :: proc()") && strings.has_suffix(declaration.text,"}"),"Declaration source includes its signature and full body")
    start=strings.index(text,"\"héllo\"")
    literal:=source_content_for_location("sample.odin",text,e.Source_Location{offset=start,end_offset=start+len("\"héllo\""),line=5})
    smoke_expect(literal.text=="\"héllo\"" && literal.first_line==5 && literal.last_line==5,"Source spans preserve UTF-8 bytes and original literal spelling")
    line:=source_content_for_location("sample.odin",text,e.Source_Location{line=5})
    smoke_expect(line.first_line==5 && strings.contains(line.text,"value :="),"Line-only locations keep their original file line")
    smoke_expect(!source_content_for_location("sample.odin",text,e.Source_Location{line=100}).available,"Unavailable source lines do not invent source text")
    smoke_expect(!source_content_for_file("").available,"An empty file selection has no source content")
}

source_content_catalog_smoke_checks :: proc(a:^Editor) {
    smoke_expect(a.catalog!=nil,"Source content checks have an indexed catalog")
    checked:=false
    for &entry in a.catalog.entries {
        if !entry.project_source || entry.kind!=.Procedure || entry.body==nil || entry.file==nil { continue }
        content:=source_content_for_entry(&entry)
        start,end:=entry.source.offset,entry.source.end_offset
        smoke_expect(content.available && content.text==entry.file.src[start:end],"Catalog procedure excerpts preserve the whole original declaration")
        smoke_expect(content.first_line==entry.source.line && content.first_line>=1,"Catalog procedure excerpts retain file line numbers")
        smoke_expect(strings.contains(content.text,e.source_slice(entry.file,entry.body)),"Procedure excerpt includes the indexed body")
        checked=true
    }
    smoke_expect(checked,"Source content checks inspect an original project procedure")
}
