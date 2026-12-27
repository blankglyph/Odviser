package main

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import ui "../ui"
import e "../engine"

SOURCE_OUTLINE_ROW_HEIGHT :: i32(CATALOG_TREE_ROW_HEIGHT)

state_outline_selection :: proc(a:^Editor,index:int) -> State_Request {
    symbols:=a.source_outline.symbols
    if index<0 || index>=len(symbols) || !strings.has_suffix(a.source_view_content.file,".odin") { return {} }
    s:=symbols[index]
    if s.catalog_kind!=.Global { return {} }
    if s.parent>=0 {
        if symbols[s.parent].kind!="Struct" && symbols[s.parent].kind!="Raw Union" { return {} }
        return {file=s.source.file,offset=s.source.offset}
    }
    return {file=s.source.file,global_name=s.name}
}

source_outline_container :: proc(a:^Editor) -> ^ui.Container {
    ui.push_id(&a.ui,"Source sidebar"); defer ui.pop_id(&a.ui)
    return ui.get_container(&a.ui,"Symbols")
}

source_outline_ui :: proc(a:^Editor) {
    ctx:=&a.ui; content:=a.source_view_content; outline:=&a.source_outline
    markdown:=e.markdown_path(content.file)
    row(ctx,22); ui.heading(ctx,"Heading outline" if markdown else "Symbol outline")
    if !content.available { row(ctx,50); ui.text(ctx,"Select a file in Source view to browse its symbols."); return }
    if outline.excluded { row(ctx,26); ui.text(ctx,outline.error); return }
    if !content.whole_file {
        row(ctx,60); ui.text(ctx,"The outline lists symbols in a complete file.")
        row(ctx,26); if button(ctx,"Show entire file") { show_entire_source_file(a) }
        return
    }
    row(ctx,22); ui.label(ctx,fit_text(filepath.base(content.file),a.right_width-24,16))
    row(ctx,22); ui.label(ctx,fmt.tprintf("%d %s / Click to jump",len(outline.symbols),"headings" if markdown else "symbols"))
    if selection:=state_outline_selection(a,outline.selected-1); selection.file!="" {
        row(ctx,26)
        if button(ctx,STATE_ACTION) { state_request(a,selection) }
    }
    if outline.error!="" { row(ctx,42); ui.text(ctx,outline.error if c_source_path(content.file) || e.asm_source_path(content.file) || e.ld_source_path(content.file) else "Some symbols may be missing: source has syntax errors.") }
    can_expand,can_collapse:=false,false
    for symbol in outline.symbols {
        if symbol.child_count==0 { continue }
        can_expand=can_expand || symbol.collapsed
        can_collapse=can_collapse || !symbol.collapsed
    }
    columns(ctx,2)
    if ui.action_button(ctx,"Expand all",can_expand) { source_outline_set_all_collapsed(outline,false) }
    if ui.action_button(ctx,"Collapse all",can_collapse) { source_outline_set_all_collapsed(outline,true) }
    visible:=source_outline_visible(outline)
    available:=max(i32(1),ui.get_layout(ctx).body.h-ui.get_layout(ctx).next_row)
    row(ctx,available); area:=ui.layout_next(ctx); cnt:=ui.get_container(ctx,"Symbols")
    if outline.reset_scroll { cnt.scroll={}; outline.reset_scroll=false }
    cnt.content_size={max(0,area.w-ctx.style.padding*2-ctx.style.scrollbar_size),i32(max(1,len(visible)))*SOURCE_OUTLINE_ROW_HEIGHT}
    cnt.scroll.x=0
    ui.layout_set_next(ctx,area,false); ui.begin_panel(ctx,"Symbols")
    defer { ui.end_panel(ctx); cnt.content_size={max(0,cnt.body.w-ctx.style.padding*2),i32(max(1,len(visible)))*SOURCE_OUTLINE_ROW_HEIGHT} }
    if len(visible)==0 { row(ctx,26); ui.label(ctx,"No headings in this file" if markdown else "No symbols in this file"); return }
    layout:=ui.get_layout(ctx).body
    first:=max(0,int((cnt.scroll.y-ctx.style.padding)/SOURCE_OUTLINE_ROW_HEIGHT))
    last:=min(len(visible),first+int(cnt.body.h/SOURCE_OUTLINE_ROW_HEIGHT)+3)
    for position in first..<last {
        index:=visible[position]; symbol:=&outline.symbols[index]
        rect:=ui.Rect{cnt.body.x,layout.y+i32(position)*SOURCE_OUTLINE_ROW_HEIGHT,cnt.body.w,SOURCE_OUTLINE_ROW_HEIGHT}
        indent:=i32(0)
        for parent:=symbol.parent; parent>=0; parent=outline.symbols[parent].parent { indent+=CATALOG_TREE_INDENT }
        disclosure:=ui.Rect{layout.x+indent,rect.y,CATALOG_TREE_DISCLOSURE_WIDTH,rect.h}
        icon:=ui.Rect{disclosure.x+disclosure.w,rect.y+(rect.h-16)/2,16,16}

        ui_id(ctx,index)
        defer ui.pop_id(ctx)
        jump_id:=ui.get_id(ctx,"jump")
        fold_id:=ui.get_id(ctx,"disclosure")
        target:=rect
        if symbol.child_count>0 {
            if ui.button_pressed(ctx,fold_id,disclosure) { symbol.collapsed=!symbol.collapsed }
            target.x=disclosure.x+disclosure.w
            target.w=max(0,rect.x+rect.w-target.x)
        }
        if ui.button_pressed(ctx,jump_id,target) { source_outline_jump(a,index) }
        if !markdown && a.popup==.None && .RIGHT in ctx.mouse_released_bits && ui.hot(ctx,target) {
            source_outline_jump(a,index)
            request_documentation_menu(a,state=state_outline_selection(a,index))
        }

        ui.list_row_background(ctx,rect,outline.selected==index+1,ctx.focus_id==jump_id)
        draw_tree_guides(ctx,layout.x,disclosure)
        if symbol.child_count>0 {
            if ctx.focus_id==fold_id { ui.draw_rect(ctx,disclosure,ctx.style.colors[.BUTTON_FOCUS]) }
            arrow:=ui.Icon.COLLAPSED if symbol.collapsed else ui.Icon.EXPANDED
            ui.draw_icon(ctx,arrow,disclosure,ctx.style.colors[.TEXT])
        }
        glyph:=catalog_symbol_icon(symbol.catalog_kind)
        if markdown { ui.draw_control_text(ctx,"#",icon,.ACCENT,{.ALIGN_CENTER}) }
        else { ui.draw_icon(ctx,glyph.icon,icon,glyph.color) }
        line:=fmt.tprintf("%d",symbol.source.line)
        line_x:=rect.x+rect.w-ctx.style.padding-ctx.text_width(ctx.style.font,line)
        ui.draw_text(ctx,ctx.style.font,line,{line_x,rect.y+(rect.h-ctx.text_height(ctx.style.font))/2},ctx.style.colors[.SECONDARY_TEXT])
        label:=symbol.display if symbol.display!="" else symbol.name
        if symbol.display=="" && symbol.parent>=0 && symbol.detail!="" { label=fmt.tprintf("%s: %s",label,symbol.detail) }
        // Inline struct/procedure types can span several source lines. Their
        // compact outline labels must stay within a single clickable row.
        label,_=strings.replace_all(label,"\r"," ",context.temp_allocator)
        label,_=strings.replace_all(label,"\n"," ",context.temp_allocator)
        label,_=strings.replace_all(label,"\t"," ",context.temp_allocator)
        label_x:=icon.x+icon.w
        label_rect:=ui.Rect{label_x,rect.y,max(0,line_x-label_x),rect.h}
        ui.draw_control_text(ctx,fit_text(label,f32(label_rect.w-2*ctx.style.padding),ui_font_size(ctx.style.font)),label_rect,.TEXT)
    }
}

source_file_inspector :: proc(a:^Editor) {
    ctx:=&a.ui; content:=a.source_view_content; outline:=&a.source_outline
    row(ctx,22); ui.heading(ctx,"File")
    row(ctx,48); ui.text(ctx,content.file)
    row(ctx,22); ui.label(ctx,fmt.tprintf("%d lines / Read-only source",content.last_line))
    if outline.selected>0 && outline.selected<=len(outline.symbols) {
        symbol:=&outline.symbols[outline.selected-1]
        row(ctx,22); ui.heading(ctx,"Selected heading" if e.markdown_path(content.file) else "Selected symbol")
        row(ctx,26); ui.label(ctx,fit_text(symbol.name,a.right_width-24,16))
        row(ctx,22); ui.label(ctx,fmt.tprintf("%s / line %d",symbol.kind,symbol.source.line))
        row(ctx,100); ui.text(ctx,symbol.detail)
    }
}

source_side_panel_ui :: proc(a:^Editor,w,h:f32) {
    ctx:=&a.ui
    if !panel(ctx,"Source sidebar",inspector_panel_rect(a,w,h)) { return }
    defer ui.end_window(ctx)
    labels:=[?]string{"Inspector","Outline"}
    active:=0 if a.source_side_tab==.Inspector else 1
    if selected:=bordered_tab_strip(ctx,"Source sidebar tabs",labels[:],active); selected>=0 {
        a.source_side_tab=.Inspector if selected==0 else .Outline
    }
    if a.source_side_tab==.Outline { source_language_actions(a); source_outline_ui(a); return }
    available:=max(i32(1),ui.get_layout(ctx).body.h-ui.get_layout(ctx).next_row)
    row(ctx,available); ui.begin_panel(ctx,"Source details"); defer ui.end_panel(ctx)
    if a.source_view_content.whole_file { source_language_actions(a) }
    memory_path_controls(a)
    if overlay:=a.cleanup_review.tracking.overlay; overlay!=nil {
        tracking_site_inspector(a,overlay.by_site[a.source_location][:])
    }
    if source_memory_active(a) { memory_inspector(a,nil) }
    else if a.source_view_content.available && a.source_view_content.whole_file { source_file_inspector(a) }
    else { inspector_contents(a,w,h) }
}
