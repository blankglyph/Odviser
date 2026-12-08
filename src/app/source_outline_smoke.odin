package main

import "core:fmt"
import ui "../ui"

source_outline_smoke_hover_file :: proc(a:^Editor,key:string) {
    row,index,ok:=catalog_explorer_smoke_row(a,key)
    smoke_expect(ok,"Outline fixture file is visible in Explorer")
    cnt:=catalog_tree_container(a)
    // The final file can sit below hundreds of expanded declarations. Clamp
    // before computing its hit point, just as the actual scrollbar does.
    cnt.scroll.y=clamp(i32(index)*CATALOG_TREE_ROW_HEIGHT-cnt.body.h/3,0,max(0,cnt.content_size.y+2*a.ui.style.padding-cnt.body.h))
    smoke_mouse(catalog_explorer_smoke_position(a,row,index,false))
}

source_outline_smoke_hover_symbol :: proc(a:^Editor,name:string,disclosure:=false) {
    index:=source_outline_find(a.source_outline.symbols[:],name)
    smoke_expect(index>=0,fmt.tprintf("Outline contains %s",name))
    if index<0 { return }
    cnt:=source_outline_container(a); rows:=source_outline_visible(&a.source_outline)
    for row,position in rows { if row==index {
        cnt.scroll.y=clamp(i32(position)*SOURCE_OUTLINE_ROW_HEIGHT-cnt.body.h/3,0,max(0,cnt.content_size.y+2*a.ui.style.padding-cnt.body.h))
        indent:=i32(0); if a.source_outline.symbols[index].parent>=0 { indent=CATALOG_TREE_INDENT }
        x:=cnt.body.x+a.ui.style.padding+indent+50; if disclosure { x=cnt.body.x+a.ui.style.padding+indent+10 }
        y:=cnt.body.y+a.ui.style.padding+i32(position)*SOURCE_OUTLINE_ROW_HEIGHT-cnt.scroll.y+SOURCE_OUTLINE_ROW_HEIGHT/2
        smoke_mouse({f32(x),f32(y)}); return
    } }
    smoke_expect(false,"Outline row is expanded")
}

source_outline_smoke_hover_tab :: proc(a:^Editor,label:string) {
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if ok && text.str==label && f32(text.pos[0])>=a.graph_workspace.x+a.graph_workspace.width { smoke_mouse({f32(text.pos[0])+8,f32(text.pos[1])+8}); return }
    }
    smoke_expect(false,fmt.tprintf("Source sidebar has its %s tab",label))
}

source_outline_smoke_target :: proc(a:^Editor,name:string) {
    index:=source_outline_find(a.source_outline.symbols[:],name)
    smoke_expect(index>=0 && a.source_outline.selected==index+1,"Native Outline click selects its symbol row")
    if index<0 { return }
    line:=a.source_outline.symbols[index].source.line
    smoke_expect(a.source_view_target_line==line,"Outline highlights the original symbol line")
    title,symbol:=editor_tab_caption(a)
    smoke_expect(title==a.source_view_content.title && symbol==Catalog_Tree_Kind.File,"Outline jumps keep the file tab and icon")
    source_view_smoke_gutter(a,line)
    smoke_expect(a.source_view_content.whole_file && a.source_view_selection.kind==.Container && a.source_view_selection.container_kind==.File && a.entry_key=="","Outline clicks keep the whole file and its file selection")
}
