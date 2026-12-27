package main

import "core:fmt"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

TYPE_VIEW_VISIBLE_ROWS :: 8

type_view_name_rect :: proc(a:^Editor) -> gfx.Rectangle {
    g:=current_graph(a); if g==nil || len(g.nodes)==0 { return {} }
    r:=node_rect(a,g,&g.nodes[0]); return {r.x+8*g.zoom,r.y+54*g.zoom,r.width-16*g.zoom,26*g.zoom}
}

type_view_table_rect :: proc(a:^Editor) -> gfx.Rectangle {
    g:=current_graph(a); if g==nil || len(g.nodes)==0 { return {} }
    r:=node_rect(a,g,&g.nodes[0]); return {r.x+8*g.zoom,r.y+110*g.zoom,r.width-16*g.zoom,f32(clamp(len(a.type_view.rows),1,TYPE_VIEW_VISIBLE_ROWS))*28*g.zoom+6}
}

type_view_scrolls_at :: proc(a:^Editor,g:^e.Graph,mouse:gfx.Vector2) -> bool {
    if compact_flow(a) || !type_root_view(a) || len(a.type_view.rows)<=TYPE_VIEW_VISIBLE_ROWS { return false }
    if len(g.nodes)==0 || g.nodes[0].collapsed || g.zoom<0.65 { return false }
    return gfx.contains(mouse,type_view_table_rect(a))
}

type_view_cell :: proc(a:^Editor,label:string,buffer:^Text_Buffer,r:ui.Rect,editable:bool,full_text:string="") -> bool {
    ctx:=&a.ui
    ui_id(ctx,label); defer ui.pop_id(ctx)
    if editable {
        id:=ui.get_id(ctx,"value"); result:=ui.textbox_raw(ctx,buffer.bytes[:],&buffer.length,id,r)
        if .SUBMIT in result { ui.set_focus(ctx,0) }
        return .CHANGE in result
    }
    text:=text_get(buffer); if full_text!="" { text=full_text }
    ui.read_only_field(ctx,r,text)
    return false
}

type_view_controls_ui :: proc(a:^Editor) {
    g:=current_graph(a); if g==nil || len(g.nodes)==0 || g.nodes[0].collapsed || g.zoom<0.65 { return }
    if !gfx.overlaps(node_rect(a,g,&g.nodes[0]),a.canvas) { return }
    ctx:=&a.ui; state:=&a.type_view; description:=&state.description
    entry:=visual_code_entry_identity(a,state.key,description.source,.Type)
    editable:=entry!=nil && explorer_write_error(a,description.source.file)==""
    managed:=e.project_type_for_entry(&a.project,a.root,entry)
    rect:=ui.Rect{i32(a.canvas.x),i32(a.canvas.y),i32(a.canvas.width),i32(a.canvas.height)}
    cnt:=ui.get_container(ctx,"Type controls"); cnt.rect=rect
    if !ui.begin_window(ctx,"Type controls",rect,{.NO_FRAME,.NO_CLOSE,.NO_RESIZE,.NO_TITLE,.NO_SCROLL}) { return }; defer ui.end_window(ctx)
    old_font,old_padding:=ctx.style.font,ctx.style.padding
    ctx.style.font=ui.Font(uintptr(i32(clamp(14*g.zoom,10,22)))); ctx.style.padding=3
    defer { ctx.style.font=old_font; ctx.style.padding=old_padding }
    r:=node_rect(a,g,&g.nodes[0]); name_rect:=type_view_name_rect(a)
    ui.draw_text(ctx,ctx.style.font,"Name",{i32(name_rect.x),i32(r.y+34*g.zoom)},{140,151,169,255})
    _=type_view_cell(a,"type-name",&state.name,{i32(name_rect.x),i32(name_rect.y),i32(name_rect.width),i32(name_rect.height)},editable)
    table:=type_view_table_rect(a)
    has_names:=description.kind!="Union"; enum_type:=description.kind=="Enum"
    columns:=2; if !has_names { columns=1 }; if description.values && !enum_type { columns=3 }
    column_width:=i32(table.width)/i32(columns)
    labels:=[3]string{"Name","Type","Bits"}; if enum_type { labels[1]="Value" }; if !has_names { labels[0]="Type" }
    ui_id(ctx,state.key); defer ui.pop_id(ctx)
    panel_rect:=ui.Rect{i32(table.x),i32(table.y),i32(table.width),i32(table.height)}
    members_cnt:=ui.get_container(ctx,"Type members"); members_cnt.content_size={0,i32(len(state.rows))*i32(28*g.zoom)}; members_cnt.scroll.x=0
    ui.layout_set_next(ctx,panel_rect,false); ui.begin_panel(ctx,"Type members")
    body:=ui.get_layout(ctx).body
    visible_width:=max(1,members_cnt.body.w-ctx.style.padding*2); column_width=visible_width/i32(columns)
    for &row,index in state.rows {
        member:=description.members[index]
        y:=body.y+i32(index)*i32(28*g.zoom)
        if y+i32(28*g.zoom)<members_cnt.body.y || y>members_cnt.body.y+members_cnt.body.h { continue }
        ui_id(ctx,index)
        cell:=ui.Rect{body.x,y,column_width-2,i32(24*g.zoom)}
        if (description.kind=="Struct" || description.kind=="Raw Union") && member.name_source.end_offset>member.name_source.offset {
            target:=ui.Rect{body.x,y,visible_width,cell.h}
            if a.popup==.None && .RIGHT in ctx.mouse_released_bits && ui.hot(ctx,target) {
                request_documentation_menu(a,state={file=member.name_source.file,offset=member.name_source.offset})
            }
        }
        if has_names {
            _=type_view_cell(a,"name",&row.name,cell,editable && member.name_source.end_offset>member.name_source.offset)
            cell.x+=column_width
        }
        if !enum_type {
            if type_view_cell(a,"type",&row.type_name,cell,editable && member.type_source.end_offset>member.type_source.offset && len(member.type_name)<len(row.type_name.bytes),member.type_name) {
                // a,b: T share one source type. Editing either cell updates both.
                for &other,other_index in state.rows { if description.members[other_index].type_source==member.type_source { text_set(&other.type_name,text_get(&row.type_name)) } }
            }
            cell.x+=column_width
        }
        if description.values {
            value_editable:=editable && (member.enum_value || member.value_source.end_offset>member.value_source.offset) && len(member.value)<len(row.value.bytes) && managed==nil
            _=type_view_cell(a,"value",&row.value,cell,value_editable,member.value)
        }
        ui.pop_id(ctx)
    }
    if len(state.rows)==0 { ui.draw_text(ctx,ctx.style.font,"No members",{body.x,body.y},{140,151,169,255}) }
    ui.end_panel(ctx); members_cnt.content_size={0,i32(max(1,len(state.rows)))*i32(28*g.zoom)}
    for column in 0..<columns {
        ui.draw_text(ctx,ctx.style.font,labels[column],{members_cnt.body.x+3+i32(column)*column_width,i32(table.y-20*g.zoom)},{140,151,169,255})
    }
    footer_y:=table.y+table.height+8*g.zoom
    if editable {
        half:=(r.width-20*g.zoom)/2
        ui.layout_set_next(ctx,{i32(r.x+8*g.zoom),i32(footer_y),i32(half),i32(26*g.zoom)},false)
        if button(ctx,"Apply") { _=type_view_apply(a); return }
        ui.layout_set_next(ctx,{i32(r.x+12*g.zoom+half),i32(footer_y),i32(half),i32(26*g.zoom)},false)
        if button(ctx,"Revert") { load_type_view(a,entry,true); ui.set_focus(ctx,0); return }
    } else { ui.draw_text(ctx,ctx.style.font,"Read-only source",{i32(table.x),i32(footer_y)},{140,151,169,255}) }
    detail:=description.detail; if state.error!="" { detail=state.error }
    if detail!="" { ui.draw_text(ctx,ctx.style.font,fit_text(detail,r.width-16*g.zoom,ui_font_size(ctx.style.font)),{i32(table.x),i32(footer_y+32*g.zoom)},{224,191,120,255}) }
}

draw_type_card_body :: proc(a:^Editor,g:^e.Graph,n:^e.Node,r:gfx.Rectangle) {
    if g.zoom>=0.65 { return }
    size:=i32(max(9,14*g.zoom))
    draw_text(fit_text(n.name,r.width-16*g.zoom,size),r.x+8*g.zoom,r.y+54*g.zoom,size,ink)
    draw_text(fmt.tprintf("%d members",len(a.type_view.rows)),r.x+8*g.zoom,r.y+94*g.zoom,size,muted)
}

type_view_inspector :: proc(a:^Editor) {
    ctx:=&a.ui; state:=&a.type_view
    row(ctx,22); ui.label(ctx,fmt.tprintf("%s / %s",state.description.kind,text_get(&state.name)))
    row(ctx,24); ui.label(ctx,fmt.tprintf("%d member rows",len(state.rows)))
    if state.description.kind=="Struct" || state.description.kind=="Raw Union" {
        row(ctx,46); ui.text(ctx,"Right-click a member to find state writers.")
    }
    source_location_preview(a,state.description.source)
    if explorer_write_error(a,state.description.source.file)=="" {
        row(ctx,60); ui.text(ctx,"Edit the name and member cells on the type card. Apply saves the declaration; Revert restores its current source.")
    } else { row(ctx,45); ui.text(ctx,"Member names and types are shown on the type card.") }
    if state.error!="" { row(ctx,85); ui.text(ctx,state.error) }
    if err:=explorer_write_error(a,state.description.source.file); err!="" { row(ctx,85); ui.text(ctx,err) }
}
