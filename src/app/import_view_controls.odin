package main

import "core:fmt"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

import_view_field_rect :: proc(a:^Editor,path:=false) -> gfx.Rectangle {
    g:=current_graph(a); if g==nil || len(g.nodes)==0 { return {} }
    r:=node_rect(a,g,&g.nodes[0]); y:=f32(54); if path { y=124 }
    return {r.x+8*g.zoom,r.y+y*g.zoom,r.width-16*g.zoom,26*g.zoom}
}
import_view_required_rect :: proc(r:gfx.Rectangle,zoom:f32) -> gfx.Rectangle {
    return {r.x+8*zoom,r.y+160*zoom,r.width-16*zoom,26*zoom}
}
import_view_label :: proc(a:^Editor,r:gfx.Rectangle,y:f32,text:string,color:ui.Color={140,151,169,255}) {
    g:=current_graph(a); ctx:=&a.ui
    ui.draw_text(ctx,ctx.style.font,fit_text(text,r.width-16*g.zoom,ui_font_size(ctx.style.font)),{i32(r.x+8*g.zoom),i32(r.y+y*g.zoom)},color)
}

import_view_controls_ui :: proc(a:^Editor) {
    g:=current_graph(a); if g==nil || len(g.nodes)==0 || g.nodes[0].collapsed || g.zoom<0.65 { return }
    r:=node_rect(a,g,&g.nodes[0]); if !gfx.overlaps(r,a.canvas) { return }
    ctx:=&a.ui; state:=&a.import_view; editable:=import_view_write_error(a)==""
    rect:=ui.Rect{i32(a.canvas.x),i32(a.canvas.y),i32(a.canvas.width),i32(a.canvas.height)}
    cnt:=ui.get_container(ctx,"Import controls"); cnt.rect=rect
    if !ui.begin_window(ctx,"Import controls",rect,{.NO_FRAME,.NO_CLOSE,.NO_RESIZE,.NO_TITLE,.NO_SCROLL}) { return }; defer ui.end_window(ctx)
    old_font,old_padding:=ctx.style.font,ctx.style.padding
    ctx.style.font=ui.Font(uintptr(i32(clamp(14*g.zoom,10,22)))); ctx.style.padding=3
    defer { ctx.style.font=old_font; ctx.style.padding=old_padding }
    import_view_label(a,r,34,"Alias (empty = automatic)")
    field:=import_view_field_rect(a)
    _=type_view_cell(a,"import-alias",&state.alias,{i32(field.x),i32(field.y),i32(field.width),i32(field.height)},editable)
    effective:=e.import_effective_alias(text_get(&state.alias),text_get(&state.path))
    hint:=fmt.tprintf("Name: %s",effective); if effective=="_" { hint="No namespace (_)" }
    import_view_label(a,r,86,hint)
    import_view_label(a,r,104,"Import path")
    field=import_view_field_rect(a,true)
    _=type_view_cell(a,"import-path",&state.path,{i32(field.x),i32(field.y),i32(field.width),i32(field.height)},editable,state.description.path)
    checkbox:=widget_rect(import_view_required_rect(r,g.zoom))
    ui.layout_set_next(ctx,checkbox,false)
    _=ui.checkbox(ctx,"Required (@require)",&state.required,editable)
    collection:="Relative package / file scope"
    if colon:=strings.index(text_get(&state.path),":"); colon>=0 { collection=fmt.tprintf("Collection: %s / file scope",text_get(&state.path)[:colon]) }
    import_view_label(a,r,196,collection)
    _,status:=import_view_destination(a)
    import_view_label(a,r,220,status)
    y:=f32(250)
    if editable {
        half:=(r.width-20*g.zoom)/2
        ui.layout_set_next(ctx,{i32(r.x+8*g.zoom),i32(r.y+y*g.zoom),i32(half),i32(26*g.zoom)},false)
        if button(ctx,"Apply") { _=import_view_apply(a); return }
        ui.layout_set_next(ctx,{i32(r.x+12*g.zoom+half),i32(r.y+y*g.zoom),i32(half),i32(26*g.zoom)},false)
        if button(ctx,"Revert") { entry:=visual_code_entry_identity(a,state.key,state.description.source,.Import); load_import_view(a,entry,true); ui.set_focus(ctx,0); return }
    } else { import_view_label(a,r,y,"Read-only source") }
    ui.layout_set_next(ctx,{i32(r.x+8*g.zoom),i32(r.y+286*g.zoom),i32(r.width-16*g.zoom),i32(26*g.zoom)},false)
    if button(ctx,"Load package in Explorer") { import_view_load_package(a); return }
    if state.error!="" { import_view_label(a,r,316,state.error,{224,191,120,255}) }
}

draw_import_card_body :: proc(a:^Editor,g:^e.Graph,n:^e.Node,r:gfx.Rectangle) {
    if g.zoom>=0.65 { return }
    size:=i32(max(9,14*g.zoom))
    draw_text(fit_text(n.name,r.width-16*g.zoom,size),r.x+8*g.zoom,r.y+54*g.zoom,size,ink)
    draw_text(fit_text(n.import_path,r.width-16*g.zoom,size),r.x+8*g.zoom,r.y+124*g.zoom,size,muted)
}

import_view_inspector :: proc(a:^Editor) {
    ctx:=&a.ui; state:=&a.import_view
    row(ctx,22); ui.label(ctx,fmt.tprintf("Import / %s",e.import_effective_alias(text_get(&state.alias),text_get(&state.path))))
    source_location_preview(a,state.description.source)
    row(ctx,75); ui.text(ctx,"The alias is local to this file. Leave it empty for an automatic name, or use _ to import without a namespace.")
    row(ctx,60); ui.text(ctx,"Required keeps the package in use even without named references. Imports configure the file before procedures execute.")
    destination,status:=import_view_destination(a)
    row(ctx,22); ui.label(ctx,status)
    if destination!="" { row(ctx,90); ui.text(ctx,destination) }
    if err:=import_view_write_error(a); err!="" { row(ctx,90); ui.text(ctx,err) }
    else { row(ctx,85); ui.text(ctx,"Apply saves the import and renames matching alias uses in this file. Local names are protected. Revert restores the indexed source.") }
    if state.error!="" { row(ctx,95); ui.text(ctx,state.error) }
}
