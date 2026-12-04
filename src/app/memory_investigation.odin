package main

import "core:os"
import "core:strings"
import e "../engine"
import ui "../ui"

Memory_Investigation_View :: enum { Source, VisualCode }

memory_investigation_path :: proc(settings_root:string) -> string {
    return e.join_path(settings_root,"memory-investigation-view.txt")
}

load_memory_investigation_view :: proc(settings_root:string) -> Memory_Investigation_View {
    if settings_root=="" { return .Source }
    path:=memory_investigation_path(settings_root)
    if e.validate_plain_path(path)!="" { return .Source }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    return .VisualCode if err==nil && strings.trim_space(string(data))=="visual-code" else .Source
}

set_memory_investigation_view :: proc(a:^Editor,view:Memory_Investigation_View) {
    if view==a.memory_investigation_view { return }
    a.memory_investigation_view=view
    if a.settings_root=="" || startup_run_is_automated(a) { return }
    path:=memory_investigation_path(a.settings_root)
    err:=e.validate_plain_path(path)
    if err=="" {
        stored:="source\n" if view==.Source else "visual-code\n"
        err=e.write_metadata_file(path,transmute([]u8)stored)
    }
    if err!="" { set_status(a,"Could not save the memory investigation view: %s",err) }
}

memory_investigation_setting :: proc(a:^Editor) {
    ctx:=&a.ui
    row(ctx,18); ui.caption(ctx,"Open memory sites in")
    choices:=[2]ui.Radio_Option(Memory_Investigation_View){
        {value=.Source,label="Source"}, {value=.VisualCode,label="Visual Code"},
    }
    if view,activated:=ui.radio_group(ctx,"Memory investigation view",choices,a.memory_investigation_view); activated {
        set_memory_investigation_view(a,view)
    }
}

memory_site_buttons :: proc(a:^Editor,site:e.Cleanup_Site,source_label,visual_label:string,follow_path:=true) {
    ctx:=&a.ui; entry:=&a.catalog.entries[site.entry]
    visual_available:=entry.kind==.Type || entry.body!=nil
    preferred:=a.memory_investigation_view if visual_available else .Source
    alternate:=Memory_Investigation_View.VisualCode if preferred==.Source else .Source
    for destination,i in ([2]Memory_Investigation_View{preferred,alternate}) {
        if destination==.VisualCode && !visual_available { continue }
        label:=source_label if destination==.Source else visual_label
        opt:=ui.Options{.ALIGN_CENTER}
        if i==0 { opt+={.PRIMARY} }
        row(ctx)
        if .SUBMIT in ui.button(ctx,label,opt=opt) { request_memory_site(a,site,destination,follow_path) }
    }
}

request_memory_site :: proc(a:^Editor,site:e.Cleanup_Site,destination:Memory_Investigation_View,follow_path:=true) {
    entry:=&a.catalog.entries[site.entry]
    a.tabs.request={kind=.MemorySite,definition={source=site.source,file=entry.file,entry=entry},memory_destination=destination}
    v:=&a.cleanup_review
    if follow_path && entry.body!=nil && v.page!=.Resets && v.path_choice.valid {
        a.tabs.request.path=memory_graph_bookmark(v)
    }
}

request_memory_path_step :: proc(a:^Editor,link:Memory_Graph_Path) {
    destination:=a.memory_investigation_view
    if a.view_mode==.Source { destination=.Source }
    if a.view_mode==.VisualCode { destination=.VisualCode }
    a.tabs.request={kind=.MemorySite,path=link,memory_destination=destination}
}

open_memory_source :: proc(a:^Editor,target:Source_Definition) -> bool {
    loc:=target.source
    content:=a.source_view_content
    if a.view_mode!=.Source || !content.whole_file || a.source_view_selection.kind!=.Container || !same_path(content.file,loc.file) {
        select_catalog_container(a,.File,loc.file,target.entry)
    } else if target.entry!=selected_catalog_entry(a) {
        set_catalog_selected_entry(a,target.entry)
        a.visual_code_selection_unavailable=!visual_code_declaration_available(target.entry)
        selection:=View_Selection{kind=.Container,path=content.file,container_kind=.File}
        if entry:=target.entry; entry!=nil { selection.entry_key=entry.key; selection.entry_source=entry.source }
        a.source_view_selection=own_view_selection(a,selection)
    }
    if !a.source_view_content.available { return false }
    indexed:=target.file
    if indexed==nil && target.entry!=nil { indexed=target.entry.file }
    exact:=indexed==nil || a.source_view_content.text==indexed.src
    source_reveal_location(a,loc,exact)
    a.source_outline.selected=0
    a.source_side_tab=.Inspector
    if !exact { a.status="Source changed since indexing. Showing the recorded line." }
    return true
}
