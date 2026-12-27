package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

ink :: gfx.Color{224,230,239,255}
muted :: gfx.Color{140,151,169,255}
accent :: gfx.Color{108,198,174,255}
ui_font,heading_font:gfx.Font
relation_view :: proc(a:^Editor) -> bool { return a.view_mode==.Relationships && a.viewing }
canvas_scope_visible :: proc(a:^Editor,g:^e.Graph,scope:e.Id) -> bool {
    if canvas_cache_matches(a,g) { return a.canvas_cache.visible_scopes[scope] }
    if relation_view(a) { return scope==current_scope(a,g) }
    return e.flow_scope_visible(g,scope,current_scope(a,g))
}
canvas_node_visible :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> bool {
    return n!=nil && canvas_scope_visible(a,g,n.scope) && (relation_view(a) || !canvas_hidden_entry(a,g,n) && canvas_folded_owner(a,g,n.id)==0)
}
canvas_scale :: proc(a:^Editor,g:^e.Graph) -> e.Vec2 {
    return {g.zoom*canvas_horizontal_scale(a),g.zoom}
}
world_to_screen :: proc(a:^Editor,g:^e.Graph,p:e.Vec2) -> gfx.Vector2 {
    return gfx.Vector2((p+g.pan)*canvas_scale(a,g))+gfx.Vector2{a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2}
}
screen_to_world :: proc(a:^Editor,g:^e.Graph,p:gfx.Vector2) -> e.Vec2 {
    return e.Vec2(p-gfx.Vector2{a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2})/canvas_scale(a,g)-g.pan
}
node_rect :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> gfx.Rectangle {
    p:=world_to_screen(a,g,n.position); height:=e.flow_layout_node_height(n); width:=e.flow_node_width(g,n)
    if !n.collapsed && !relation_view(a) {
        if compact_flow(a) && n.kind!=.Frame { height=compact_card_height(n) }
        height+=f32(len(canvas_folded_stores(a,g,n)))*e.FOLDED_STORE_ROW_HEIGHT
    }
    if n.kind==.Frame { height=max(100,n.size[1]) }; if n.collapsed { height=34 }
    if relation_view(a) { size:=relationship_card_size(n,a.package_cards); width=size.x; height=size.y }
    return {p.x,p.y,width*canvas_scale(a,g).x,height*g.zoom}
}
socket_position :: proc(a:^Editor,g:^e.Graph,n:^e.Node,s:e.Id,output:bool) -> gfx.Vector2 {
    if !relation_view(a) {
        owner:=canvas_folded_owner(a,g,n.id)
        if owner!=0 {
            call:=canvas_node_by_id(a,g,owner); socket:=e.socket_by_id(n,s,output)
            if output && socket!=nil && socket.kind==.Execution { return socket_position(a,g,call,e.execution_output_socket(call),true) }
            if call.collapsed { r:=node_rect(a,g,call); return {r.x+r.width,r.y+r.height/2} }
            row:=folded_store_rect(a,g,n)
            return {row.x+row.width,row.y+row.height/2}
        }
    }
    r:=node_rect(a,g,n); list:=n.inputs[:]; if output { list=n.outputs[:] }
    if relation_view(a) { for item,i in list { if item.id==s { x:=r.x; if output { x+=r.width }; return {x,r.y+r.height*(f32(i+1)/f32(len(list)+1))} } } }
    for item,i in list { if item.id==s {
        x:=r.x; if output { x+=r.width }
        y:=e.flow_node_socket_offset(n)+f32(i)*24
        if compact_flow(a) { y=compact_socket_y(n,i,output) }
        if n.collapsed { y=17 }
        return {x,r.y+y*g.zoom}
    } }; return {r.x,r.y}
}
socket_color :: proc(s:e.Socket) -> gfx.Color {
    if s.kind==.Execution { return ink }; if s.type_name=="bool" { return {208,131,171,255} }; if s.type_name=="string" { return {224,191,120,255} }
    if s.type_name=="?" { return {145,150,158,255} }; if strings.has_prefix(s.type_name,"f") { return accent }; if e.numeric_type(s.type_name) { return {118,165,229,255} }; return {170,141,222,255}
}
OUTGOING_ARROW_COLOR :: gfx.Color{255,235,75,255}
RELATIONSHIP_COLORS :: [e.Relationship_Category]gfx.Color{
    .Call=accent, .Type={178,145,225,255}, .Data={230,191,109,255},
    .Import={119,166,232,255}, .Uncertain={220,108,126,255},
}

relation_color :: proc(s:^e.Socket) -> gfx.Color {
    if s==nil { return muted }
    switch s.name {
    case "calls": return RELATIONSHIP_COLORS[.Call]
    case "types": return RELATIONSHIP_COLORS[.Type]
    case "uses": return RELATIONSHIP_COLORS[.Data]
    case "imports": return RELATIONSHIP_COLORS[.Import]
    }
    return muted
}

Relationship_Arrow :: struct {
    start,control1,control2,base,tip,direction:gfx.Vector2,
    head:f32,
}

relationship_arrow_shape :: proc(a:^Editor,g:^e.Graph,from,to:^e.Node,link:e.Link) -> Relationship_Arrow {
    source:=node_rect(a,g,from)
    target:=node_rect(a,g,to)
    start:gfx.Vector2
    tip:=gfx.Vector2{target.x,target.y+target.height/2}
    if call_path_active(a) {
        site:=a.call_map.sites[link.id]
        start={source.x+source.width,source.y+source.height*f32(site.output_index+1)/f32(len(from.outputs)+1)}
        tip.y=target.y+target.height*f32(site.input_index+1)/f32(len(to.inputs)+1)
    } else { start=socket_position(a,g,from,link.from_socket,true) }
    direction:=gfx.Vector2{1,0}
    departure:=direction
    gap_x:=max(target.x-(source.x+source.width),source.x-(target.x+target.width))
    gap_y:=max(target.y-(source.y+source.height),source.y-(target.y+target.height))
    gap:=max(gap_x,gap_y)
    if from.id==to.id {
        // A recursive reference leaves and re-enters the card on its right.
        start.y=source.y+(start.y-source.y)*0.5
        tip={start.x,target.y+target.height*0.5+(tip.y-target.y)*0.5}
        direction={-1,0}
        gap=max(f32(28),68*g.zoom)
    } else if gap_y>gap_x {
        fraction:=(start.y-source.y)/source.height
        start.x=source.x+source.width*fraction
        tip.x=target.x+target.width*(tip.y-target.y)/target.height
        if source.y<target.y {
            start.y=source.y+source.height
            tip.y=target.y
            direction={0,1}
        } else {
            start.y=source.y
            tip.y=target.y+target.height
            direction={0,-1}
        }
        departure=direction
    } else if source.x>target.x {
        start.x=source.x
        tip.x=target.x+target.width
        direction={-1,0}
        departure=direction
    }

    // End the shaft at the base so even a steep curve enters the head squarely.
    head:=min(clamp(14*g.zoom,f32(8),22),max(f32(3),0.8*gap))
    base:=tip-direction*head
    bend:=max(f32(0),gap-head)*0.5
    if from.id==to.id { bend=gap }
    control1:=start+departure*bend
    control2:=base-direction*bend
    return {start,control1,control2,base,tip,direction,head}
}

// Keep the selected connection above crossing arrows without obscuring card text.
Foreground_Arrow :: struct {
    shape:Relationship_Arrow,
    color:gfx.Color,
    label:string,
    broken:bool,
}

arrow_width :: proc(zoom:f32,highlighted:bool) -> f32 {
    return max(f32(1.5),2*zoom)+(2 if highlighted else 0)
}

draw_arrow_shape :: proc(a:^Editor,g:^e.Graph,arrow:Relationship_Arrow,color:gfx.Color,label:string,selected:bool,broken:=false,approach:[]gfx.Vector2=nil) {
    using shape:=arrow
    margin:=head+2
    lo,hi:=start,start
    for axis in 0..<2 {
        lo[axis]=min(start[axis],control1[axis],control2[axis],base[axis],tip[axis])
        hi[axis]=max(start[axis],control1[axis],control2[axis],base[axis],tip[axis])
        for p in approach { lo[axis]=min(lo[axis],p[axis]); hi[axis]=max(hi[axis],p[axis]) }
    }
    if hi.x+margin<a.canvas.x || lo.x-margin>a.canvas.x+a.canvas.width ||
       hi.y+margin<a.canvas.y || lo.y-margin>a.canvas.y+a.canvas.height { return }

    width:=arrow_width(g.zoom,selected)
    gfx.curved_arrow(start,control1,control2,base,tip,direction,head,width,color,
                      RELATIONSHIP_COLORS[.Uncertain] if broken else color,approach)
    if label!="" {
        middle:=gfx.cubic_point(start,control1,control2,base,0.5)
        draw_text(label,middle.x+4,middle.y-15,12,color)
    }
}

call_arrow_at :: proc(a:^Editor,g:^e.Graph,mouse:gfx.Vector2,card:e.Id=0) -> e.Id {
    cached:=canvas_cache_matches(a,g)
    if !cached { canvas_cache_prepare(a,g) }
    defer { if !cached { canvas_cache_invalidate(a) } }
    closest:=f32(7); hit:e.Id
    for link in g.links {
        if card!=0 && card!=link.to_node { continue }
        from,to:=canvas_node_by_id(a,g,link.from_node),canvas_node_by_id(a,g,link.to_node)
        if from==nil || to==nil { continue }
        using shape:=relationship_arrow_shape(a,g,from,to,link)
        margin:=max(closest,head*0.52)
        if mouse.x<min(start.x,control1.x,control2.x,tip.x)-margin || mouse.x>max(start.x,control1.x,control2.x,tip.x)+margin ||
           mouse.y<min(start.y,control1.y,control2.y,tip.y)-margin || mouse.y>max(start.y,control1.y,control2.y,tip.y)+margin { continue }
        offset:=tip-mouse
        along:=offset.x*direction.x+offset.y*direction.y
        if along>=-0.5 && along<=head && math.abs(offset.x*direction.y-offset.y*direction.x)<=along*0.52+0.5 { return link.id }
        if card!=0 { continue }
        buffer:gfx.Curve_Buffer = ---
        curve:=gfx.cubic_points(&buffer,start,control1,control2,base)
        distance:=min(gfx.path_distance(curve,mouse),gfx.path_distance({base,tip},mouse))
        if distance<=closest { closest=distance; hit=link.id }
    }
    return hit
}
draw_text :: proc(text:string,x,y:f32,size:i32,color:gfx.Color) { gfx.draw_text(ui_font,text,{x,y},f32(size),color) }

// Return on the outside of the cards so a right-to-left wire never runs
// behind its source or enters the loop through the wrong side.
loop_back_path :: proc(a:^Editor,g:^e.Graph,from,to:^e.Node,p,q:gfx.Vector2) -> [6]gfx.Vector2 {
    pad:=max(f32(8),22*g.zoom)
    top:=min(node_rect(a,g,from).y,node_rect(a,g,to).y)-pad
    right:=max(p.x,q.x)+pad; left:=min(p.x,q.x)-pad
    return {p,{right,p.y},{right,top},{left,top},{left,q.y},q}
}

draw_loop_back :: proc(a:^Editor,g:^e.Graph,from,to:^e.Node,p,q:gfx.Vector2,width:f32,color:gfx.Color) {
    path:=loop_back_path(a,g,from,to,p,q)
    right,left,top:=path[2].x,path[3].x,path[2].y
    if right<a.canvas.x || left>a.canvas.x+a.canvas.width || top>a.canvas.y+a.canvas.height || max(p.y,q.y)<a.canvas.y { return }
    head:=clamp(8*g.zoom,f32(4),8)
    middle:=(right+left)/2
    path[5]={q.x-head,q.y}
    gfx.stroke_path(path[:],width,color)
    gfx.arrowhead({middle+head/2,top},{middle-head/2,top},{-1,0},head/2,width,color)
    gfx.arrowhead(path[5],q,{1,0},head/2,width,color)
}
utf8_prefix :: proc(s:string,limit:int) -> string {
    n:=clamp(limit,0,len(s))
    for n>0 && n<len(s) && s[n]&0xc0==0x80 { n-=1 }
    return s[:n]
}
short_text :: proc(s:string,max_length:int) -> string {
    if len(s)<=max_length { return s }
    return fmt.tprintf("%s...",utf8_prefix(s,max_length))
}
fit_text :: proc(s:string,width:f32,size:i32,face:=ui_font) -> string {
    if gfx.measure(face,s,f32(size)).x<=width { return s }
    if gfx.measure(face,"...",f32(size)).x>width { return "" }
    lo,hi:=0,len(s)
    for lo<hi {
        mid:=(lo+hi+1)/2
        label:=fmt.tprintf("%s...",utf8_prefix(s,mid))
        if gfx.measure(face,label,f32(size)).x<=width { lo=mid } else { hi=mid-1 }
    }
    return fmt.tprintf("%s...",utf8_prefix(s,lo))
}
node_display_title :: proc(a:^Editor,n:^e.Node) -> string {
    if n.kind==.TypeDefinition { return n.type_name }
    if n.kind==.ImportDefinition { return "Import" }
    if operator_card(n) { return e.operator_family(n.type_name) }
    if !relation_view(a) {
        if n.kind==.Branch { return "If / Else" }
        if e.string_node(n) { return "String" }
        if e.character_node(n) { return "Character" }
        if variable_card(n) { return variable_card_title(n) }
    }
    return n.name
}
draw_node :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    r:=node_rect(a,g,n); if !gfx.overlaps(r,a.canvas) { return }
    if n.kind==.Frame { gfx.fill_rect(r,{69,81,102,50}); gfx.outline(r,1,{93,105,125,255}); draw_text(n.name,r.x+12,r.y+9,16,muted); return }
    selected:=a.selection[n.id] || n.id==a.selected
    focused:=relation_view(a) && a.relation_focus!="" && n.callee==a.relation_focus
    body_color:=gfx.Color{31,42,49,255}
    header_color:=gfx.Color{49,65,75,255}
    if !relation_view(a) {
        #partial switch n.kind {
        case .Entry, .Return: header_color={39,83,74,255}
        case .Call: header_color={43,66,94,255}
        case .Variable, .Declare, .Assign, .Read: header_color={86,66,45,255}
        case .Branch, .While, .Range, .ConditionalOperand, .Defer, .Continue, .Break, .LabeledBlock, .Switch, .TypeSwitch, .SwitchCase, .CaseMatch, .Fallthrough, .Ternary, .When, .OrElse: header_color={76,57,89,255}
        }
    }
    detail_color:=muted
    border:=gfx.Color{69,84,95,255}
    thickness:=f32(1.5)
    if selected || focused { border=accent; thickness=2 }
    if focused {
        header_color={40,103,92,255}
        body_color={27,61,59,255}
        detail_color={191,217,211,255}
        thickness=2.5
    } else if !relation_view(a) && operator_card(n) {
        tint:=socket_color(e.Socket{type_name=n.type_name})
        header_color={u8(24+int(tint.r)/4),u8(28+int(tint.g)/4),u8(36+int(tint.b)/4),255}
    }
    for d in a.diagnostics { if d.graph==g.id && d.node==n.id { border={224,117,123,255} } }
    if label,related:=memory_node_mark(a,n); label!="" {
        if related && !selected { border=accent; thickness=2 }
        if a.memory_view.labels && r.width>=45 {
            draw_text(fit_text(label,r.width,12),r.x,r.y-16,12,accent)
        }
    }
    if groups:=tracking_node_groups(a,g,n.id); len(groups)>0 {
        count:=tracking_count(a.cleanup_review.tracking.overlay,groups)
        tint:=gfx.Color{245,193,111,255}
        if !selected { border=tint; thickness=2 }
        if r.width>=45 && g.zoom>=0.4 { draw_text(fit_text(fmt.tprintf("Run ×%d",count),r.width,12),r.x,r.y+r.height+2,12,tint) }
    }
    gfx.fill_rect({r.x+3,r.y+4,r.width,r.height},{9,12,17,160})
    gfx.fill_rect(r,body_color)
    header_height:=f32(32); if compact_flow(a) && !n.collapsed { header_height=COMPACT_HEADER_HEIGHT }
    gfx.fill_rect({r.x,r.y,r.width,header_height*g.zoom},header_color)
    gfx.outline(r,thickness,border)
    if g.zoom<0.27 { return }
    title:=node_display_title(a,n)
    if compact_flow(a) { draw_compact_card(a,g,n,r,title); return }
    size:=i32(max(9,16*g.zoom))
    if g.read_only && !relation_view(a) { size=max(size,11); if g.zoom>=0.55 { size=max(size,14) } }
    title_x:=r.x+12*g.zoom
    if relation_view(a) {
        height:=header_height*g.zoom
        icon_size:=min(height-2,max(10,18*g.zoom))
        draw_catalog_glyph(relationship_node_glyph(n),{title_x,r.y+(height-icon_size)/2},icon_size)
        title_x+=icon_size+6*g.zoom
    }
    title_width:=r.x+r.width-12*g.zoom-title_x
    gfx.draw_text(heading_font,fit_text(title,title_width,size,heading_font),{title_x,r.y+8*g.zoom},f32(size),ink)
    if n.kind==.TypeDefinition { if !n.collapsed { draw_type_card_body(a,g,n,r) }; return }
    if n.kind==.ImportDefinition { if !n.collapsed { draw_import_card_body(a,g,n,r) }; return }
    if relation_view(a) {
        if g.zoom>=0.4 {
            small:=i32(max(9,13*g.zoom))
            if card,ok:=a.package_cards[n.id]; ok {
                if n.collapsed {
                    path:=package_directory_label(n)
                    draw_text(fit_text(path,r.width-24*g.zoom,small),r.x+12*g.zoom,r.y+42*g.zoom,small,detail_color)
                    draw_text(package_file_count(card),r.x+12*g.zoom,r.y+65*g.zoom,small,detail_color)
                } else { draw_package_files(a,n,card,r,g.zoom,detail_color) }
                return
            }
            if n.collapsed { return }
            kind:=fmt.tprintf("%s / %s",n.type_name,n.import_alias)
            if focused { kind=fmt.tprintf("Focus · %s",kind) }
            draw_text(fit_text(kind,r.width-24*g.zoom,small),r.x+12*g.zoom,r.y+42*g.zoom,small,detail_color)
            lines:=strings.split(n.value,"\n",context.temp_allocator)
            if len(lines)>0 { draw_text(fit_text(lines[0],r.width-24*g.zoom,small),r.x+12*g.zoom,r.y+65*g.zoom,small,detail_color) }
            if n.source.line>0 { draw_text(fmt.tprintf("line %d",n.source.line),r.x+12*g.zoom,r.y+88*g.zoom,i32(max(9,11*g.zoom)),detail_color) }
        }
        return
    }
    if g.zoom<0.4 { return }
    if n.collapsed { return }
    if g.read_only && g.zoom<0.55 {
        // At overview zoom the case labels are what distinguishes each route.
        if e.inline_loop(n) {
            for socket in n.inputs { if socket.kind==.Execution && socket.name=="Repeat" {
                pos:=socket_position(a,g,n,socket.id,false)
                gfx.rect_i(i32(pos.x-2),i32(pos.y-2),4,4,socket_color(socket))
                draw_text(socket.name,pos.x+5,pos.y-5,9,ink)
            } }
        }
        if len(n.branch_arms)>0 {
            for socket in n.outputs {
                if socket.kind!=.Execution { continue }
                pos:=socket_position(a,g,n,socket.id,true)
                gfx.rect_i(i32(pos.x-2),i32(pos.y-2),4,4,socket_color(socket))
                label:=fit_text(socket.name,r.width-12,9)
                draw_text(label,pos.x-5-gfx.measure(ui_font,label,9).x,pos.y-5,9,ink)
            }
        }
        return
    }
    detail_size:=i32(max(10,13*g.zoom)); if g.read_only { detail_size=max(detail_size,12) }
    // Emit passive widgets with the same painter as panel controls, in the
    // card's own draw order so overlapping nodes still cover its fields.
    passive:=g.read_only || g.zoom<0.65
    ctx:=&a.ui
    first:=len(ctx.commands)
    old_font,old_pad:=ctx.style.font,ctx.style.padding
    if passive {
        ctx.style.font=ui.Font(detail_size); ctx.style.padding=max(1,i32(4*g.zoom))
        ui.push_clip_rect(ctx,widget_rect(a.canvas))
        if variable_card(n) { ui.read_only_field(ctx,widget_rect(variable_name_rect(a,g,n)),n.name) }
        if n.kind==.Declare { ui.read_only_field(ctx,widget_rect(declaration_type_rect(a,g,n)),n.type_name) }
        if n.kind==.Read { ui.checkbox_face(ctx,widget_rect(variable_address_rect(a,g,n)),"Address (&)",n.read_address,0,false) }
        if e.text_literal_node(n) { ui.read_only_field(ctx,widget_rect(string_value_rect(a,g,n)),string_value_preview(e.literal_node_edit_text(n))) }
        if operator_card(n) {
            type_a,type_b:=operator_input_types(n)
            for label,index in ([3]string{fmt.tprintf("A: %s",type_a),fmt.tprintf("B: %s",type_b),operator_label(n)}) {
                ui.read_only_field(ctx,widget_rect(node_operator_rect(a,g,n,index)),label)
            }
        }
    }
    defer if passive {
        ui.pop_clip_rect(ctx)
        ctx.style.font,ctx.style.padding=old_font,old_pad
        if len(ctx.commands)>first {
            render_controls(ctx.commands[first:])
            resize(&ctx.commands,first)
            c:=widget_rect(a.canvas); gfx.set_clip(c.x,c.y,c.w,c.h)
        }
    }
    badges:[]^e.State_Parameter
    if a.state_explorer.build!=nil && (n.kind==.Entry || procedure_root_view(a)) {
        badges=state_input_badges(a,state_graph_procedure(a,n))
    }
    for s,i in n.inputs {
        pos:=socket_position(a,g,n,s.id,false); color:=socket_color(s)
        if s.kind==.Execution { gfx.rect_i(i32(pos.x-4),i32(pos.y-4),8,8,color) } else { gfx.connector_dot(pos,5*g.zoom,arrow_width(g.zoom,false),color) }
        label:=s.name
        default_field:=s.kind==.Value && !node_input_linked(g,n,s.id,a) && g.zoom>=0.65 && (!g.read_only || s.has_default)
        if (g.read_only || variable_card(n)) && s.kind==.Value && !default_field { label=node_typed_socket_label(s,(r.width/2)-20*g.zoom,detail_size) }
        if default_field {
            box:=node_default_rect(a,g,n,i)
            draw_text(fit_text(label,box.x-pos.x-16*g.zoom,detail_size),pos.x+12*g.zoom,pos.y-f32(detail_size)/2,detail_size,muted)
            if g.read_only {
                value:=s.default_value
                if s.type_name=="string" { value=fmt.tprintf("%q",value) }
                ui.read_only_field(ctx,widget_rect(box),value)
            }
            continue
        }
        if n.kind==.Call && i<len(badges) && badges[i]!=nil {
            label=state_socket_label(s.name,badges[i].effect)
        }
        label=fit_text(label,(r.width/2)-20*g.zoom,detail_size)
        draw_text(label,pos.x+12*g.zoom,pos.y-f32(detail_size)/2,detail_size,muted)
    }
    input_index:=0
    for s,i in n.outputs {
        pos:=socket_position(a,g,n,s.id,true); color:=socket_color(s)
        if s.kind==.Execution { gfx.rect_i(i32(pos.x-4),i32(pos.y-4),8,8,color) } else { gfx.connector_dot(pos,5*g.zoom,arrow_width(g.zoom,false),color) }
        label:=s.name
        available:=(r.width/2)-20*g.zoom; if e.text_literal_node(n) || n.kind==.Read || n.kind==.Declare && s.kind==.Value { available=r.width-24*g.zoom }
        if (g.read_only || operator_card(n) || variable_card(n) || e.text_literal_node(n)) && s.kind==.Value {
            label=node_typed_socket_label(s,available,detail_size)
            if operator_card(n) && gfx.measure(ui_font,label,f32(detail_size)).x>available { label=s.type_name }
        }
        if n.kind==.Entry && s.kind==.Value {
            if input_index<len(badges) && badges[input_index]!=nil { label=state_socket_label(s.name,badges[input_index].effect) }
            input_index+=1
        }
        label=fit_text(label,available,detail_size)
        width:=gfx.measure(ui_font,label,f32(detail_size)).x
        draw_text(label,pos.x-width-12*g.zoom,pos.y-f32(detail_size)/2,detail_size,muted)
    }
    info:=n.value; if n.kind==.Call { info=n.callee }; if variable_card(n) { info=n.type_name }
    if e.is_store_node(n) { info=fmt.tprintf("%s  %s",store_operation_label(n),n.type_name) }
    if operator_card(n) || e.text_literal_node(n) || n.kind==.Declare { info="" }
    if g.read_only && n.kind==.Call && n.callee!="" { info="Double-click to open procedure" }
    if n.kind==.Branch { info="Branch options: N" }
    if n.kind==.While || n.kind==.Range { info="Enter to focus loop body" }
    if n.kind==.ConditionalOperand { info="Enter to inspect expression" }
    if n.kind==.Switch || n.kind==.TypeSwitch { info="Enter to inspect case tests" }
    if n.kind==.Ternary { info="Enter for true, Shift+Enter for false" }
    if n.kind==.When || n.kind==.StructType || n.kind==.OrElse { info=n.operation }
    if n.kind==.OrElse && n.body_scope!=0 { info="Enter to inspect fallback" }
    if n.kind==.SwitchCase || n.kind==.TypeAssertion { info=n.operation }
    if n.kind==.Fallthrough { info="Enter the next case body" }
    if n.kind==.Defer || n.kind==.Continue || n.kind==.Break { info=n.operation }
    if n.kind==.LabeledBlock { info="Enter to open block" }
    if n.kind==.BinaryOperator || n.kind==.ImplicitSelector || n.kind==.Slice || n.kind==.Context || n.kind==.MapType { info="" }
    if n.kind==.ArrayType || n.kind==.DynamicArrayType || n.kind==.SliceType || n.kind==.ProcedureLiteral { info=n.type_name }
    if info!="" {
        lines:=strings.split(info,"\n",context.temp_allocator); count:=min(len(lines),2)
        if g.read_only && n.kind!=.Source { count=min(count,1) }
        step:=max(15*g.zoom,f32(detail_size)+2); y:=r.y+(e.flow_layout_node_height(n)-12)*g.zoom-f32(detail_size)-f32(count-1)*step
        for line,i in lines { if i>=count { break }; draw_text(fit_text(line,r.width-24*g.zoom,detail_size),r.x+12*g.zoom,y+f32(i)*step,detail_size,muted) }
    }
    draw_folded_stores(a,g,n)
}
draw_canvas :: proc(a:^Editor) {
    gfx.fill_rect(a.canvas,{16,23,29,255}); g:=current_graph(a); if g==nil { draw_text("Choose a declaration to explore its relationships",a.canvas.x+35,a.canvas.y+100,18,muted); return }
    if a.cleanup_review.tracking.waiting_for_syntax && catalog_syntax_ready(a) { tracking_restore(a) }
    canvas_cache_prepare(a,g); defer canvas_cache_invalidate(a)
    gfx.set_clip(i32(a.canvas.x),i32(a.canvas.y),i32(a.canvas.width),i32(a.canvas.height)); defer gfx.clear_clip()
    gfx.dot_grid(a.canvas,world_to_screen(a,g,{0,0}),max(f32(18),40*g.zoom),{40,52,60,255})
    headers:[]Relationship_File_Header
    if relation_view(a) && a.relationship_files.active { headers=draw_relationship_file_frames(a,g) }
    for &n in g.nodes { if canvas_node_visible(a,g,&n) && n.kind==.Frame { draw_node(a,g,&n) } }
    imports:=make([dynamic]Package_Arrow,allocator=context.temp_allocator)
    foreground:=make([dynamic]Foreground_Arrow,allocator=context.temp_allocator)
    hover:=package_hover(a,g,gfx.mouse_position())
    for l in g.links {
        from,to:=canvas_node_by_id(a,g,l.from_node),canvas_node_by_id(a,g,l.to_node); if from==nil || to==nil || !canvas_scope_visible(a,g,from.scope) || !canvas_scope_visible(a,g,to.scope) { continue }
        if !relation_view(a) && (canvas_hidden_entry(a,g,from) || canvas_hidden_entry(a,g,to) || canvas_folded_link(a,g,l)) { continue }
        out:=e.socket_by_id(from,l.from_socket,true); color:=RELATIONSHIP_COLORS[.Uncertain]; if out!=nil && !l.broken { color=socket_color(out^); if relation_view(a) { color=relation_color(out) } }
        if relation_view(a) {
            if card,ok:=a.package_cards[from.id]; ok {
                collect_package_arrows(a,g,from,to,l,card,hover,&imports)
                continue
            }
            label:=""
            if call_path_active(a) {
                if g.zoom>0.55 && a.call_site==l.id {
                    location:=a.call_map.relations[a.call_map.sites[l.id].relation].source
                    label=fmt.tprintf("%d:%d",location.line,location.column)
                }
            } else if g.zoom>0.55 && (a.selected==from.id || a.selected==to.id) && out!=nil { label=out.name }
            shape:=relationship_arrow_shape(a,g,from,to,l)
            site_selected:=call_path_active(a) && a.call_site==l.id
            if site_selected || from.id==a.selected {
                tint:=ink if site_selected else OUTGOING_ARROW_COLOR
                append(&foreground,Foreground_Arrow{shape,tint,label,l.broken})
            } else { draw_arrow_shape(a,g,shape,color,label,false) }
            continue
        }
        p,q:=socket_position(a,g,from,l.from_socket,true),socket_position(a,g,to,l.to_socket,false)
        margin:=max(f32(4),8*g.zoom)
        if !l.loop_back && (max(p.x,q.x)+margin<a.canvas.x || min(p.x,q.x)-margin>a.canvas.x+a.canvas.width || max(p.y,q.y)+margin<a.canvas.y || min(p.y,q.y)-margin>a.canvas.y+a.canvas.height) { continue }
        thickness:=arrow_width(g.zoom,false)
        if compact_flow(a) && a.selected!=0 {
            if a.selection[from.id] || a.selection[to.id] || from.id==a.selected || to.id==a.selected ||
               canvas_folded_owner(a,g,from.id)==a.selected || canvas_folded_owner(a,g,to.id)==a.selected { thickness+=1.5 }
        }
        if l.loop_back { draw_loop_back(a,g,from,to,p,q,thickness,color) }
        else { gfx.wire(p,q,thickness,color) }
    }
    for arrow in imports { if arrow.layer==.Normal { draw_package_arrow(a,g,arrow) } }
    for arrow in foreground { draw_arrow_shape(a,g,arrow.shape,arrow.color,arrow.label,true,arrow.broken) }
    draw_relationship_file_headers(headers,g.zoom)
    for &n in g.nodes { if canvas_node_visible(a,g,&n) && n.kind!=.Frame { draw_node(a,g,&n) } }
    draw_package_origins(a,g,imports[:],hover)
    draw_memory_path_overlay(a,g)
    if call_path_active(a) && a.call_query.allocators { draw_allocator_overlay(a,g) }
    if a.wire_node!=0 { n:=canvas_node_by_id(a,g,a.wire_node); if n!=nil { p:=socket_position(a,g,n,a.wire_socket,a.wire_output); mouse:=gfx.mouse_position(); if a.wire_output { gfx.wire(p,mouse,2,accent) } else { gfx.wire(mouse,p,2,accent) } } }
    if a.box_select { mouse:=gfx.mouse_position(); r:=gfx.Rectangle{min(mouse.x,a.box_start.x),min(mouse.y,a.box_start.y),math.abs(mouse.x-a.box_start.x),math.abs(mouse.y-a.box_start.y)}; gfx.fill_rect(r,{108,198,174,25}); gfx.outline(r,1,accent) }
    if a.cutting || a.lazy { gfx.line(a.cut_start,gfx.mouse_position(),2,{224,132,150,255}) }
    if a.drag_catalog { draw_text("Drop procedure to create a call",gfx.mouse_position().x+14,gfx.mouse_position().y+8,15,accent) }
    if g.read_only {
        label:="VISUAL CODE  /  round sockets: values / square sockets: order / Tab: parent"
        if type_root_view(a) { label="TYPE DEFINITION  /  Name and member cells" }
        if import_root_view(a) { label="IMPORT  /  File alias and package path" }
        if relation_view(a) { label="RELATIONSHIPS  /  arrows point to the dependency" }
        if call_path_active(a) { label="CALL PATHS  /  select an arrow to see the Odin call site" }
        draw_text(label,a.canvas.x+16,a.canvas.y+12,14,muted)
        if call_path_active(a) {
            y:=a.canvas.y+a.canvas.height-26
            draw_text("Calls",a.canvas.x+16,y,13,accent)
            draw_text("Conditional or unresolved",a.canvas.x+72,y,13,RELATIONSHIP_COLORS[.Uncertain])
        } else if relation_view(a) {
            y:=a.canvas.y+a.canvas.height-26
            x:=a.canvas.x+16
            available:=available_relationship_filters(a)
            colors:=RELATIONSHIP_COLORS
            for label,category in RELATIONSHIP_FILTER_LABELS {
                if category not_in available { continue }
                draw_text(label,x,y,13,colors[category])
                x+=gfx.measure(ui_font,label,13).x+24
            }
            if len(g.nodes)==0 { draw_text("No relationships match these filters",a.canvas.x+30,a.canvas.y+80,19,muted) }
            else if g.zoom<0.35 { draw_text("Wheel zooms / select a declaration for a focused view",a.canvas.x+16,a.canvas.y+34,14,accent) }
        }
    }
    if compact_flow(a) && a.popup==.None && !a.moving && !a.grab && a.wire_node==0 { draw_compact_hover(a,g) }
    if relation_view(a) && a.popup==.None && !a.moving && !a.grab {
        mouse:=gfx.mouse_position()
        if gfx.contains(mouse,a.canvas) {
            hovered:=canvas_node_by_id(a,g,node_at(a,g,mouse))
            if hovered!=nil {
                if hover.id==hovered.id && hover.file<0 {
                    draw_package_importers(a,g,hovered,a.package_cards[hover.id])
                    return
                }
                if card,ok:=a.package_cards[hovered.id]; ok && !hovered.collapsed {
                    local:=screen_to_world(a,g,mouse)-hovered.position
                    if local.y>=PACKAGE_FILES_TOP {
                        draw_package_file_hover(a,card,local,mouse,g.zoom)
                        return
                    }
                }
                width:=min(f32(390),a.canvas.width-20); height:=f32(82)
                x:=clamp(mouse.x+16,a.canvas.x+10,a.canvas.x+a.canvas.width-width-10)
                y:=clamp(mouse.y+18,a.canvas.y+10,a.canvas.y+a.canvas.height-height-10)
                box:=gfx.Rectangle{x,y,width,height}; gfx.fill_rect(box,{15,21,30,250}); gfx.outline(box,1,accent)
                draw_text(fit_text(hovered.name,width-24,16),x+12,y+10,16,ink)
                draw_text(fit_text(fmt.tprintf("%s / %s",hovered.type_name,hovered.import_alias),width-24,14),x+12,y+34,14,muted)
                detail:=hovered.value
                if hovered.source.file!="" { relative,_:=e.relative_path(a.root,hovered.source.file,context.temp_allocator); detail=fmt.tprintf("%s:%d",relative,hovered.source.line) }
                else { lines:=strings.split(detail,"\n",context.temp_allocator); if len(lines)>0 { detail=lines[0] } }
                draw_text(fit_text(detail,width-24,14),x+12,y+56,14,muted)
            }
        }
    }
}
node_at :: proc(a:^Editor,g:^e.Graph,p:gfx.Vector2) -> e.Id {
    for i:=len(g.nodes)-1;i>=0;i-=1 { n:=&g.nodes[i]; if canvas_node_visible(a,g,n) && n.kind!=.Frame && gfx.contains(p,node_rect(a,g,n)) {
        if !relation_view(a) && !n.collapsed { for id in canvas_folded_stores(a,g,n) { store:=canvas_node_by_id(a,g,id); if gfx.contains(p,folded_store_rect(a,g,store)) { return id } } }
        return n.id
    } }
    for &n in g.nodes { if canvas_node_visible(a,g,&n) && n.kind==.Frame && gfx.contains(p,node_rect(a,g,&n)) { return n.id } }; return 0
}
socket_at :: proc(a:^Editor,g:^e.Graph,p:gfx.Vector2) -> (node,socket:e.Id,output:bool) {
    radius:=f32(10); if compact_flow(a) { radius=clamp(8*g.zoom,2,10) }
    for &n in g.nodes { if !canvas_node_visible(a,g,&n) || n.collapsed { continue }
        for s in n.inputs { q:=socket_position(a,g,&n,s.id,false); if gfx.distance(q,p)<radius { return n.id,s.id,false } }
        for s in n.outputs { q:=socket_position(a,g,&n,s.id,true); if gfx.distance(q,p)<radius { id,socket:=e.flow_socket_endpoint(g,n.id,s.id,true); return id,socket,true } }
        for id in canvas_folded_stores(a,g,&n) { store:=canvas_node_by_id(a,g,id); for s in store.outputs { if s.kind==.Value { q:=socket_position(a,g,store,s.id,true); if gfx.distance(q,p)<radius { return id,s.id,true } } } }
    }; return
}
frame_graph :: proc(a:^Editor,selected:bool) {
    g:=current_graph(a); if g==nil { return }; lo:=e.Vec2{1e8,1e8}; hi:=e.Vec2{-1e8,-1e8}; count:=0
    for &n in g.nodes {
        if !canvas_node_visible(a,g,&n) { continue }
        if selected && !a.selection[n.id] && n.id!=a.selected {
            chosen:=false; for id in canvas_folded_stores(a,g,&n) { if a.selection[id] || id==a.selected { chosen=true; break } }
            if !chosen { continue }
        }
        r:=node_rect(a,g,&n)
        size:=e.Vec2{r.width,r.height}/canvas_scale(a,g)
        for axis in 0..<2 {
            lo[axis]=min(lo[axis],n.position[axis]); hi[axis]=max(hi[axis],n.position[axis]+size[axis])
        }
        count+=1
    }
    if count==0 { return }
    if !selected && relation_view(a) && a.relationship_files.active {
        lo-=e.Vec2{FILE_FRAME_PAD,FILE_FRAME_HEADER}; hi+=e.Vec2{FILE_FRAME_PAD,FILE_FRAME_PAD}
    }
    g.pan=-(lo+hi)/2; g.zoom=clamp(min((a.canvas.width-80)/((hi[0]-lo[0])*canvas_horizontal_scale(a)),(a.canvas.height-80)/(hi[1]-lo[1])),0.05,1.2)
}
choose_connection :: proc(a:^Editor,g:^e.Graph,from,to:e.Id,force_choice:=false) {
    clear(&a.choices); na,nb:=e.node_by_id(g,from),e.node_by_id(g,to); if na==nil || nb==nil { return }
    for o in na.outputs { source,socket:=e.flow_socket_endpoint(g,from,o.id,true); for i in nb.inputs { if e.connection_error(g,source,socket,to,i.id)=="" { append(&a.choices,Connection{source,socket,to,i.id}) } } }
    if len(a.choices)==1 && !force_choice { checkpoint(a); c:=a.choices[0]; a.status=e.connect(&a.project,g,c.a,c.ao,c.b,c.bi) }
    else if len(a.choices)>0 { a.popup=.Choose } else { a.status="No compatible unconnected sockets" }
}
cut_links :: proc(a:^Editor,g:^e.Graph,start,end:gfx.Vector2) {
    changed:=false
    for i:=len(g.links)-1;i>=0;i-=1 {
        l:=g.links[i]; n,m:=e.node_by_id(g,l.from_node),e.node_by_id(g,l.to_node); if n==nil || m==nil || !canvas_scope_visible(a,g,n.scope) || !canvas_scope_visible(a,g,m.scope) { continue }
        if e.hidden_scope_entry(g,n) || e.hidden_scope_entry(g,m) || e.folded_internal_link(g,l) { continue }
        p,q:=socket_position(a,g,n,l.from_socket,true),socket_position(a,g,m,l.to_socket,false)
        buffer:gfx.Curve_Buffer = ---
        loop:[6]gfx.Vector2
        path:[]gfx.Vector2
        if l.loop_back { loop=loop_back_path(a,g,n,m,p,q); path=loop[:] }
        else { path=gfx.wire_points(&buffer,p,q) }
        hit:=false
        for k in 1..<len(path) {
            collision:gfx.Vector2
            if gfx.segments_intersect(start,end,path[k-1],path[k],&collision) { hit=true; break }
        }
        if hit { if !changed { checkpoint(a); changed=true }; e.disconnect_link(g,l.id) }
    }
}
duplicate_selected :: proc(a:^Editor,g:^e.Graph) {
    if g.read_only { return }; checkpoint(a); selected:[dynamic]e.Id; selected.allocator=context.temp_allocator
    for &n in g.nodes { if a.selection[n.id] || n.id==a.selected {
        if e.hidden_scope_entry(g,&n) { continue }; append(&selected,n.id)
        for id in e.folded_call_stores(g,&n) { if !a.selection[id] && id!=a.selected { append(&selected,id) } }
    } }
    duplicates:=e.duplicate_nodes(&a.project,g,selected[:]); clear(&a.selection)
    for id in duplicates { a.selection[id]=true; a.selected=id }
}
begin_move :: proc(a:^Editor,g:^e.Graph) {
    if !g.read_only { remember_node_positions(g) }
    if !g.read_only { checkpoint(a) }; if a.move_positions==nil { a.move_positions=make(map[e.Id]e.Vec2) }; clear(&a.move_positions)
    for &n in g.nodes { if a.selection[n.id] {
        owner:=e.folded_store_owner(g,n.id); moved:=n.id; if owner!=0 { moved=owner }
        node:=e.node_by_id(g,moved); if node!=nil { a.move_positions[moved]=node.position }
        for id in e.folded_call_stores(g,node) { a.move_positions[id]=e.node_by_id(g,id).position }
    } }; a.dirty=true
    for &frame in g.nodes { if frame.kind!=.Frame || !a.selection[frame.id] { continue }; r:=node_rect(a,g,&frame)
        for &n in g.nodes { if !canvas_node_visible(a,g,&n) { continue }; nr:=node_rect(a,g,&n); if n.scope==frame.scope && gfx.contains({nr.x+nr.width/2,nr.y+nr.height/2},r) { a.move_positions[n.id]=n.position; for id in e.folded_call_stores(g,&n) { a.move_positions[id]=e.node_by_id(g,id).position } } }
    }
}
call_navigation_entry :: proc(a:^Editor,g:^e.Graph,n:^e.Node) -> ^e.Catalog_Entry {
    if a.catalog==nil || n.callee=="" { return nil }
    context.allocator=context.temp_allocator
    if procedure_root_view(a) { return visual_code_entry_identity(a,a.visual_code_root_key,a.visual_code_root_source) }
    if g.read_only { return e.unique_active_catalog_entry(a.catalog,n.callee) }
    package_path:=e.canonical_path(e.join_path(a.root,g.package_dir))
    if n.import_path!="" { package_path=e.import_destination(&a.project.config,package_path,n.import_path) }
    return e.unique_active_catalog_entry(a.catalog,e.cat(package_path,"::",n.callee))
}

enter_body_scope :: proc(a:^Editor,g:^e.Graph,scope:e.Id) {
    append(&a.navigation,capture_navigation(a,g,entered_scope=scope))
    a.scope=scope; a.selected=0; clear(&a.selection)
    if !g.read_only { remember_node_positions(g); checkpoint(a); e.layout_scope_left_to_right(g,current_scope(a,g),e.flow_layout_width(g)); a.dirty=true }
    frame_procedure_flow(a)
}

enter_selected :: proc(a:^Editor,g:^e.Graph,other:bool) {
    a.click_node=0
    n:=e.node_by_id(g,a.selected); if n==nil { return }
    if relation_view(a) {
        if call_path_active(a) {
            start_call_query(a,view_selection_entry(a,{entry_key=n.callee,entry_source=n.source})); return
        }
        if a.catalog!=nil && n.callee!="" { if entry:=e.catalog_entry(a.catalog,n.callee); entry!=nil { focus_declaration(a,entry) } }
        return
    }
    if n.kind==.Branch && len(n.branch_arms)>0 {
        index:=0
        if other { if !e.branch_has_else(n) { a.status="This If / Else has no Else branch."; return }; index=len(n.branch_arms)-1 }
        branch_sidebar_focus_arm(a,g,n,index); return
    }
    if n.body_scope!=0 {
        scope:=n.else_scope if other && n.else_scope!=0 else n.body_scope
        enter_body_scope(a,g,scope)
    }
    else if n.kind==.Fallthrough {
        if target:=e.node_by_id(g,n.next_case); target!=nil { enter_body_scope(a,g,target.body_scope) }
    }
    else if n.kind==.Call && (g.read_only || n.callee_id==0) {
        if literal:=e.procedure_call_literal(g,n); literal!=nil && literal.body_scope!=0 { enter_body_scope(a,g,literal.body_scope) }
        else if a.catalog!=nil && n.callee!="" {
            entry:=call_navigation_entry(a,g,n)
            enter_source_procedure(a,g,entry)
        }
        else { a.status="This call could not be resolved to an indexed procedure." }
    }
    else if n.kind==.Call && n.callee_id!=0 {
        append(&a.navigation,capture_navigation(a,g)); open_graph(a,n.callee_id,true)
        target:=current_graph(a); if target!=nil { remember_node_positions(target); checkpoint(a); e.layout_scope_left_to_right(target,current_scope(a,target),e.flow_layout_width(target)); a.dirty=true }
        frame_procedure_flow(a)
    }
}
cancel_canvas_gesture :: proc(a:^Editor) {
    a.canvas_middle_drag=false
    if a.grab || a.moving {
        if g:=current_graph(a); g!=nil {
            for id,position in a.move_positions {
                if n:=e.node_by_id(g,id); n!=nil { n.position=position }
            }
        }
    }
    a.wire_node=0; a.wire_socket=0; a.wire_output=false
    a.grab=false; a.moving=false; a.box_armed=false; a.box_select=false
    a.cutting=false; a.lazy=false; a.drag_catalog=false; a.pending_click_node=0; a.click_node=0
}

// Apply motion before node widgets record screen coordinates. The canvas draws
// the cards later, using the same camera and node positions as those widgets.
update_canvas_motion :: proc(a:^Editor) {
    g:=current_graph(a)
    if g==nil || !gfx.focused() || gfx.input_cancelled() { a.canvas_middle_drag=false; return }
    if gfx.key_pressed(.ESCAPE) && (a.canvas_middle_drag || a.moving || a.grab || a.pending_click_node!=0) {
        cancel_canvas_gesture(a)
        return
    }
    mouse:=gfx.mouse_position()
    if gfx.mouse_pressed(.MIDDLE) {
        start:=gfx.press_position(.MIDDLE)
        a.canvas_middle_drag=!a.ui.middle_captured && gfx.contains(start,a.canvas) && !graph_sidebar_blocks_canvas(a,start)
        a.canvas_middle_pointer=start
    }
    zoom_factor:=f32(1)
    if a.canvas_middle_drag && (gfx.mouse_down(.MIDDLE) || gfx.mouse_released(.MIDDLE)) {
        endpoint:=mouse if gfx.mouse_down(.MIDDLE) else gfx.release_position(.MIDDLE)
        delta:=endpoint-a.canvas_middle_pointer
        if gfx.key_down(.LCTRL) || gfx.key_down(.RCTRL) {
            zoom_factor=math.exp(-delta.y*0.01)
        } else {
            if delta!={} { g.pan+=e.Vec2(delta)/canvas_scale(a,g); a.dirty=true }
            if gfx.mouse_down(.MIDDLE) && !gfx.contains(mouse,a.canvas) {
                mouse=gfx.wrap_mouse_in_rect(a.canvas)
                ui.input_mouse_move(&a.ui,i32(mouse.x),i32(mouse.y))
                a.ui.last_mouse=a.ui.mouse_pos
                a.ui.hover_root=ui.root_at(&a.ui,a.ui.mouse_pos,a.ui.frame-1)
            }
        }
        a.canvas_middle_pointer=mouse
    }
    if !gfx.mouse_down(.MIDDLE) { a.canvas_middle_drag=false }
    if graph_sidebar_blocks_canvas(a,mouse) { return }
    if gfx.contains(mouse,a.canvas) {
        wheel:=gfx.mouse_wheel()
        if wheel!=0 && (gfx.key_down(.LSHIFT) || gfx.key_down(.RSHIFT)) && scroll_package_importers(a,g,mouse,wheel) {
            a.ui.wheel.y=0
        } else if wheel!=0 && !type_view_scrolls_at(a,g,mouse) {
            zoom_factor*=math.exp(wheel*0.12)
            // Zoom can reveal a scroll panel under the pointer in this frame.
            // The canvas already used this wheel event.
            a.ui.wheel.y=0
        }
        if zoom_factor!=1 {
            anchor:=screen_to_world(a,g,mouse)
            g.zoom=clamp(g.zoom*zoom_factor,0.05,2.5)
            g.pan+=screen_to_world(a,g,mouse)-anchor
            a.dirty=true
        }
    }
    // Commit to a move only after the pointer leaves the click tolerance.
    if a.pending_click_node!=0 && (gfx.mouse_down(.LEFT) || gfx.mouse_released(.LEFT)) && gfx.distance(mouse,a.drag_start)>4 {
        a.pending_click_node=0; a.click_node=0
        begin_move(a,g); a.moving=true; a.last_mouse=a.drag_start
    }
    if a.moving && (gfx.mouse_down(.LEFT) || gfx.mouse_released(.LEFT)) || a.grab && !gfx.mouse_pressed(.LEFT) {
        delta:=e.Vec2(mouse-a.last_mouse)/canvas_scale(a,g)
        for &node in g.nodes {
            if _,moving:=a.move_positions[node.id]; moving { node.position+=e.Vec2{delta.x,delta.y} }
        }
        a.last_mouse=mouse
    }
}

NODE_OPEN_SOURCE_LABEL :: "Open source in new tab"

open_node_context_menu :: proc(a:^Editor,g:^e.Graph) -> bool {
    modifiers:=gfx.mouse_press_modifiers(.RIGHT)
    if modifiers.ctrl || modifiers.alt { return false }
    press,release:=gfx.press_position(.RIGHT),gfx.release_position(.RIGHT)
    if !gfx.contains(press,a.canvas) || !gfx.contains(release,a.canvas) || gfx.distance(press,release)>4 ||
       graph_sidebar_blocks_canvas(a,press) || graph_sidebar_blocks_canvas(a,release) { return false }
    hit:=node_at(a,g,release)
    if hit==0 || node_at(a,g,press)!=hit { return false }
    node:=canvas_node_by_id(a,g,hit)
    if node==nil { return false }
    a.node_menu_source=node.source
    a.node_menu_source.file=strings.clone(node.source.file,mem.dynamic_arena_allocator(&a.session_arena))
    open_pointer_action_menu(a,&a.node_menu,.NodeMenu,release)
    return true
}

canvas_input :: proc(a:^Editor) {
    g:=current_graph(a); if g==nil || a.popup!=.None { return }; mouse:=gfx.mouse_position(); inside:=gfx.contains(mouse,a.canvas)
    ctrl:=gfx.key_down(.LCTRL)||gfx.key_down(.RCTRL); shift:=gfx.key_down(.LSHIFT)||gfx.key_down(.RSHIFT); alt:=gfx.key_down(.LALT)||gfx.key_down(.RALT)
    if a.drag_catalog && gfx.mouse_released(.LEFT) { if inside { add_catalog_call(a,a.drag_key,screen_to_world(a,g,mouse)) }; a.drag_catalog=false; return }
    focused:=inside && a.ui.focus_id==0 && !a.node_control_hover
    if focused {
        if gfx.key_pressed(.HOME) { frame_graph(a,false) }; if gfx.key_pressed(.KP_PERIOD) || gfx.key_pressed(.PERIOD) { frame_graph(a,true) }
        if !g.read_only && (gfx.key_pressed(.F3) || shift&&gfx.key_pressed(.A)) { a.popup=.Add; a.add_position=screen_to_world(a,g,mouse); a.replace_id=0; text_set(&a.query,"") }
        if shift&&gfx.key_pressed(.W) { a.popup=.Helpers }
        if shift&&gfx.key_pressed(.S) && !g.read_only { a.popup=.Add; a.replace_id=a.selected; a.add_position=screen_to_world(a,g,mouse); text_set(&a.query,"") }
        if gfx.key_pressed(.RETURN) || gfx.key_pressed(.TAB) && !gfx.key_press_modifiers(.TAB).ctrl && (relation_view(a) || shift) {
            enter_selected(a,g,shift); return
        }
        if gfx.key_pressed(.BACKSPACE) { go_parent(a); return }
        if gfx.key_pressed(.B) { a.box_armed=true }
        if gfx.key_pressed(.A) && !shift && !ctrl { for &n in g.nodes { if canvas_node_visible(a,g,&n) { a.selection[n.id]=true } } }
        if gfx.key_pressed(.H) {
            if !g.read_only { checkpoint(a) }
            for &n in g.nodes {
                if canvas_node_visible(a,g,&n) && (a.selection[n.id] || n.id==a.selected) { n.collapsed=!n.collapsed; a.dirty=true }
            }
            if relation_view(a) && package_relationship_view(a) && a.compact_packages { layout_package_cards(a,.Resize) }
        }
        if !g.read_only && shift&&gfx.key_pressed(.D) { duplicate_selected(a,g) }
        if !g.read_only && (gfx.key_pressed(.DELETE)||gfx.key_pressed(.X)) && !ctrl { checkpoint(a); ids:[dynamic]e.Id; for &n in g.nodes { if a.selection[n.id] || n.id==a.selected { append(&ids,n.id); for id in e.folded_call_stores(g,&n) { append(&ids,id) } } }; for id in ids { e.delete_node(g,id) }; clear(&a.selection); a.selected=0 }
        if gfx.key_pressed(.G) && a.selected!=0 { begin_move(a,g); a.grab=true; a.last_mouse=mouse }
    }
    if gfx.key_pressed(.ESCAPE) { cancel_canvas_gesture(a); return }
    if inside && !a.node_control_hover && gfx.mouse_pressed(.RIGHT) { if ctrl && !g.read_only { a.cutting=true; a.cut_start=mouse } else if alt && !g.read_only { a.lazy=true; a.lazy_node=node_at(a,g,mouse); a.cut_start=mouse } }
    if gfx.mouse_released(.RIGHT) {
        if a.cutting { cut_links(a,g,a.cut_start,mouse) }
        if a.lazy { choose_connection(a,g,a.lazy_node,node_at(a,g,mouse),shift) }
        if !a.cutting && !a.lazy && !gfx.mouse_down(.LEFT) && !gfx.mouse_down(.MIDDLE) && open_node_context_menu(a,g) { return }
        a.cutting=false; a.lazy=false
    }
    if inside && !a.node_control_hover && gfx.mouse_pressed(.LEFT) {
        if a.grab { a.grab=false; return }
        hit:=node_at(a,g,mouse)
        if a.pinned_imports.id!=0 && (hit not_in a.package_cards || a.box_armed) { a.pinned_imports={} }
        if call_path_active(a) && !a.box_armed {
            if arrow:=call_arrow_at(a,g,mouse,hit); arrow!=0 { select_call_site(a,arrow); return }
            if n:=canvas_node_by_id(a,g,hit); n!=nil && n.callee=="" {
                for link in g.links { if link.to_node==hit { select_call_site(a,link.id); return } }
            }
        }
        if hit==0 && !a.box_armed && relation_view(a) && a.relationship_files.active && begin_file_frame_drag(a,g,mouse) { return }
        if call_path_active(a) && !a.box_armed { a.call_site=0 }
        node,socket,output:=socket_at(a,g,mouse)
        if socket!=0 && memory_available(a) && (a.memory_view.enabled || g.read_only) && !shift && !ctrl && !alt {
            owner:=e.node_by_id(g,node)
            if port:=e.socket_by_id(owner,socket,output); port!=nil && port.kind==.Value {
                if a.memory_view.enabled { memory_follow_socket(a,g,owner,port,output); return }
                a.memory_view.socket_node=node; a.memory_view.socket=socket; a.memory_view.output=output
                clear(&a.selection); a.selection[node]=true; a.selected=node; return
            }
        }
        if socket!=0 && !g.read_only { a.wire_node=node; a.wire_socket=socket; a.wire_output=output; return }
        if hit!=0 && !a.box_armed {
            a.memory_view.socket=0
            if !shift && !a.selection[hit] { clear(&a.selection) }; a.selection[hit]=true; a.selected=hit; a.source_location={}; source_preview(a); a.inspect_id=0
            n:=e.node_by_id(g,hit)
            if n!=nil && a.catalog!=nil && n.callee!="" {
                entry:^e.Catalog_Entry
                if a.view_mode==.VisualCode && n.kind==.Call { entry=call_navigation_entry(a,g,n) }
                else if call_path_active(a) { entry=view_selection_entry(a,{entry_key=n.callee,entry_source=n.source}) }
                else { entry=e.catalog_entry(a.catalog,n.callee) }
                if entry!=nil {
                    if relation_view(a) {
                        // Selecting a procedure can replace the view arena.
                        // Neither this graph nor the hit node may be reused.
                        if select_relationship_declaration(a,entry) { return }
                    } else { set_catalog_selected_entry(a,entry); a.visual_code_selection_unavailable=false }
                } else if relation_view(a) {
                    forget_view_selection(a); set_catalog_selected_entry(a,nil)
                }
            }
            if !relation_view(a) { a.visual_code_selection_unavailable=false }
            can_enter:=n!=nil && (n.kind==.Call || n.body_scope!=0 || n.kind==.Branch || n.kind==.Fallthrough && n.next_case!=0 || relation_view(a) && n.callee!="")
            if can_enter && !shift && !ctrl && !alt && socket==0 {
                a.pending_click_node=hit; a.drag_start=gfx.press_position(.LEFT)
            } else {
                a.click_node=0
                begin_move(a,g); a.moving=true; a.last_mouse=mouse
            }
        }
        else {
            a.box_select=true; a.box_start=mouse
            if !shift {
                clear(&a.selection); a.selected=0
                if relation_view(a) {
                    forget_view_selection(a)
                    set_catalog_selected_entry(a,relationship_workspace_entry(a))
                }
            }
        }
    }
    if gfx.mouse_released(.LEFT) {
        if a.pending_click_node!=0 {
            hit:=a.pending_click_node; a.pending_click_node=0
            release:=gfx.release_position(.LEFT)
            if inside && hit==a.selected && gfx.distance(release,a.drag_start)<=4 && node_at(a,g,release)==hit {
                if relation_view(a) && hit in a.package_cards {
                    package_card_click(a,g,canvas_node_by_id(a,g,hit),release,gfx.mouse_click_count(.LEFT))
                } else if gfx.mouse_click_count(.LEFT)==2 && a.click_node==hit { enter_selected(a,g,false) }
                else { a.click_node=hit }
            } else { a.click_node=0 }
            return
        }
        if a.wire_node!=0 {
            node,socket,output:=socket_at(a,g,mouse)
            if socket!=0 && output!=a.wire_output { checkpoint(a); if a.wire_output { a.status=e.connect(&a.project,g,a.wire_node,a.wire_socket,node,socket) } else { a.status=e.connect(&a.project,g,node,socket,a.wire_node,a.wire_socket) } }
            else if inside && socket==0 { a.pending_node=a.wire_node; a.pending_socket=a.wire_socket; a.pending_output=a.wire_output; a.add_position=screen_to_world(a,g,mouse); a.popup=.Add; text_set(&a.query,"") }
            a.wire_node=0
        }
        if a.box_select {
            r:=gfx.Rectangle{min(mouse.x,a.box_start.x),min(mouse.y,a.box_start.y),math.abs(mouse.x-a.box_start.x),math.abs(mouse.y-a.box_start.y)}
            for &n in g.nodes {
                if canvas_node_visible(a,g,&n) && gfx.overlaps(r,node_rect(a,g,&n)) { a.selection[n.id]=true; a.selected=n.id }
            }
            if relation_view(a) && a.selected!=0 && a.catalog!=nil {
                if node:=canvas_node_by_id(a,g,a.selected); node!=nil && node.callee!=a.entry_key {
                    forget_view_selection(a); set_catalog_selected_entry(a,e.catalog_entry(a.catalog,node.callee))
                }
            }
        }
        a.moving=false; a.box_select=false; a.box_armed=false
    }
}
