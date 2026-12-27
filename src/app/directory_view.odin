package main

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

DIRECTORY_ROW_HEIGHT :: 32

directory_view_active :: proc(a:^Editor) -> bool {
    selection:=a.source_view_selection
    return a.view_mode==.Source && selection.kind==.Container && selection.container_kind==.Directory && selection.path!=""
}

// Use the Explorer's sorted hierarchy, independent of which branches are open.
// The header can run before the first tree projection after a refresh.
directory_node :: proc(a:^Editor) -> ^Catalog_Tree_Node {
    cache:=&a.catalog_tree_cache
    if !cache.hierarchy_valid || cache.catalog!=a.catalog { return nil }
    index,ok:=cache.paths[catalog_tree_path_key(.Directory,a.source_view_selection.path)]
    if !ok { return nil }
    return &cache.nodes[index]
}

directory_open :: proc(a:^Editor,item:Catalog_Tree_Row,new_tab:bool) {
    if new_tab { request_explorer_tab(a,catalog_tree_selection(a,item)); return }
    catalog_tree_browse(a,item)
    catalog_tree_select(a,item)
    a.catalog_reveal_workspace=true
}

// Reserve the scrollbar gutter even on short lists so the headings line up.
directory_columns :: proc(ctx:^ui.Context,r:ui.Rect) -> (name,kind,details:ui.Rect) {
    width:=max(0,r.w-ctx.style.scrollbar_size)
    info:i32=124 if width>=460 else 0
    typ:i32=116 if width>=315 else 0
    name={r.x+24,r.y,max(0,width-24-typ-info),r.h}
    kind={name.x+name.w,r.y,typ,r.h}
    details={kind.x+kind.w,r.y,info,r.h}
    return
}

directory_header :: proc(a:^Editor) -> int {
    ctx:=&a.ui
    path:=a.source_view_selection.path
    root:=same_path(a.root,path)
    parent:^Catalog_Tree_Node
    node:=directory_node(a)
    if node!=nil && node.parent>=0 {
        candidate:=&a.catalog_tree_cache.nodes[node.parent]
        if candidate.row.directory!="" { parent=candidate }
    }
    width:=ui.get_layout(ctx).body.w
    memory_width:=ctx.text_width(ctx.style.font,"Memory overview")+2*ctx.style.padding+8
    summary_width:=width-55-74-44-4*ctx.style.spacing-memory_width
    if root && summary_width>0 { ui.layout_row(ctx,{55,74,44,summary_width,memory_width},24) }
    else { ui.layout_row(ctx,{55,74,44,-1},24) }
    step:=source_history_buttons(a)
    up:=ui.action_button(ctx,"Up",parent!=nil)
    if !root || summary_width>0 {
        summary:=""
        if node!=nil {
            summary=directory_item_details(node)
            if a.catalog_tree_cache.filtering { summary=fmt.tprintf("%s · filtered",summary) }
        }
        ui.caption(ctx,summary)
    }
    if root {
        if ui.action_button(ctx,"Memory overview",memory_overview_available(a)) { a.tabs.request={kind=.MemoryOverview} }
    }

    label:=path
    if root { label=filepath.base(path) }
    else if relative,ok:=e.relative_path(a.root,path,context.temp_allocator); ok {
        label=fmt.tprintf("%s / %s",filepath.base(a.root),relative)
    }
    row(ctx,26)
    title:=ui.layout_next(ctx)
    catalog_tree_icon(ctx,.Directory,{title.x+3,title.y+3,20,20})
    title.x+=24; title.w=max(0,title.w-24)
    if ctx.text_width(ctx.style.heading_font,label)>title.w-2*ctx.style.padding {
        label=fmt.tprintf("… / %s",filepath.base(path))
    }
    ui.layout_set_next(ctx,title,false)
    ui.heading(ctx,label)
    row(ctx,22)
    name,kind,details:=directory_columns(ctx,ui.layout_next(ctx))
    ui.draw_control_text(ctx,"Name",name,.SECONDARY_TEXT)
    ui.draw_control_text(ctx,"Type",kind,.SECONDARY_TEXT)
    ui.draw_control_text(ctx,"Contents",details,.SECONDARY_TEXT)
    if up { directory_open(a,parent.row,false) }
    return step
}

directory_item_type :: proc(node:^Catalog_Tree_Node) -> string {
    if node.row.kind==.Directory { return "Folder" }
    if e.markdown_path(node.row.source_file) { return "Markdown" }
    switch node.foreign_file.language {
    case .C: return "C header" if strings.has_suffix(node.row.label,".h") else "C source"
    case .ASM: return "Assembly"
    case .LD: return "Linker script"
    case .Odin: return "Odin source"
    }
    unreachable()
}

directory_item_details :: proc(node:^Catalog_Tree_Node) -> string {
    if node.row.exclusion!=.None { return "Excluded" }
    if node.preview_pending { return "" }
    if e.markdown_path(node.row.source_file) { return "Read-only" }
    count:=node.visible_count
    noun:="item" if node.row.kind==.Directory else "symbol"
    return fmt.tprintf("%d %s%s",count,noun,"" if count==1 else "s")
}

directory_view_ui :: proc(a:^Editor) {
    ctx:=&a.ui
    cache:=&a.catalog_tree_cache
    folder:=directory_node(a)
    children:[]int
    if folder!=nil {
        children=folder.children[:]
        if folder.visible_count!=len(children) || len(folder.declarations)>0 {
            filtered:=make([dynamic]int,0,folder.visible_count,context.temp_allocator)
            for child in children {
                if cache.nodes[child].visible { append(&filtered,child) }
            }
            children=filtered[:]
        }
    }
    cnt:=ui.get_container(ctx,"Source view")
    if a.source_view_reset_scroll {
        if ctx.autoscroll.target==cnt { ctx.autoscroll={} }
        cnt.scroll={}; a.source_view_reset_scroll=false
    }
    cnt.scroll.x=0
    size:=ui.Vec2{0,i32(len(children))*DIRECTORY_ROW_HEIGHT}
    cnt.content_size=size
    if !panel(ctx,"Source view",a.graph_workspace,true,background=.BASE) { return }
    defer { ui.end_window(ctx); cnt.content_size=size }
    source_history_record(a,cnt.scroll)
    if len(children)==0 {
        message:="No indexed files or folders in this directory."
        if folder!=nil && folder.row.exclusion!=.None { message="This folder is excluded from analysis." }
        else if a.catalog==nil { message="Loading folder…" if folder==nil || folder.preview_pending else "No matching files or folders." }
        else if folder==nil { message="This folder is no longer in the source index." }
        else if cache.filtering { message="No items match the Explorer filters." }
        row(ctx,32); ui.caption(ctx,message)
        return
    }

    layout:=ui.get_layout(ctx).body
    first:=max(0,int((cnt.scroll.y-ctx.style.padding)/DIRECTORY_ROW_HEIGHT))
    last:=min(len(children),first+int(cnt.body.h/DIRECTORY_ROW_HEIGHT)+3)
    for index in first..<last {
        node:=&cache.nodes[children[index]]
        item:=node.row
        rect:=ui.Rect{layout.x,layout.y+i32(index)*DIRECTORY_ROW_HEIGHT,layout.w,DIRECTORY_ROW_HEIGHT}
        id:=ui.get_id(ctx,item.key)
        excluded:=item.exclusion!=.None
        pressed:=!excluded && ui.button_pressed(ctx,id,rect)
        if !excluded {
            ui.list_row_background(ctx,rect,false,ctx.focus_id==id)
            if ui.hot(ctx,rect) { a.source_links.hovered=true }
        }
        catalog_tree_icon(ctx,item.kind,{rect.x+4,rect.y+7,18,18},excluded,item.source_file)
        columns_rect:=rect
        columns_rect.w=max(0,i32(a.graph_workspace.width)-2*ctx.style.padding)
        name,kind,details:=directory_columns(ctx,columns_rect)
        label:=fit_text(item.label,f32(name.w-2*ctx.style.padding),ui_font_size(ctx.style.font))
        ui.draw_control_text(ctx,label,name,.DISABLED_TEXT if excluded else .TEXT)
        ui.draw_control_text(ctx,directory_item_type(node),kind,.SECONDARY_TEXT)
        ui.draw_control_text(ctx,directory_item_details(node),details,.SECONDARY_TEXT)
        // A second press should not open a different item that just moved
        // underneath the pointer after navigating into a subfolder.
        if pressed && !(.LEFT in ctx.mouse_pressed_bits && ctx.left_clicks==2) {
            directory_open(a,item,.CTRL in ctx.key_down_bits || .LEFT in ctx.mouse_pressed_bits && gfx.mouse_press_modifiers(.LEFT).ctrl)
        }
    }
}
