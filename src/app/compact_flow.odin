package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Compress world coordinates and card widths together. Saved positions and
// cameras remain in the same world space in either presentation.
COMPACT_HORIZONTAL_SCALE :: f32(0.60)
COMPACT_HEADER_HEIGHT :: f32(42)
compact_flow :: proc(a:^Editor) -> bool { return a.compact_visual_code && a.view_mode==.VisualCode }
canvas_horizontal_scale :: proc(a:^Editor) -> f32 { return COMPACT_HORIZONTAL_SCALE if compact_flow(a) else 1 }

visual_code_layout_controls :: proc(a:^Editor) {
    reset_layout_button(a)
    if .CHANGE in ui.checkbox(&a.ui,"Compact",&a.compact_visual_code) {
        cancel_canvas_gesture(a)
        if a.compact_visual_code { a.status="Compact view. Hover a node or socket for details. Clear Compact to show inline editors." }
        else { a.status="Standard node view." }
    }
}

compact_card_height :: proc(n:^e.Node) -> f32 {
    rows:=max(len(n.inputs),len(n.outputs))
    if rows==0 { return COMPACT_HEADER_HEIGHT }
    return COMPACT_HEADER_HEIGHT+8+f32(rows)*24
}

// Give opposite socket labels different baselines so each can use the
// entire width. Both sides still fit in the normal 24-unit row pitch.
compact_socket_y :: proc(n:^e.Node,index:int,output:bool) -> f32 {
    y:=COMPACT_HEADER_HEIGHT+16+f32(index)*24
    if index<len(n.inputs) && index<len(n.outputs) { y+=6 if output else -6 }
    return y
}

compact_node_detail :: proc(n:^e.Node) -> string {
    if operator_card(n) { return operator_label(n) }
    if variable_card(n) {
        if n.kind==.Read && n.read_address { return fmt.tprintf("&%s",n.name) }
        return n.name
    }
    #partial switch n.kind {
    case .ImportDefinition: return n.import_path
    case .TypeDefinition: return n.name
    case .Literal:
        if e.string_node(n) { return fmt.tprintf("%q",n.value) }
        return n.value
    case .Field,.Uninitialized: return n.value
    case .Cast,.Construct,.Slice,.Context,.MapType,.ArrayType,.SliceType,.DynamicArrayType,.ProcedureLiteral: return n.type_name
    case .Defer,.Continue,.Break: return n.operation
    case .ConditionalOperand: return "Open right operand"
    case .When,.StructType: return n.operation
    case .OrElse: return "Open fallback" if n.body_scope!=0 else n.operation
    case .Switch,.TypeSwitch: return "Inspect case tests"
    case .CaseMatch: return n.value
    case .SwitchCase,.TypeAssertion: return n.operation
    case .Ternary: return n.type_name
    case .Source:
        line:=n.value; if end:=strings.index_byte(line,'\n'); end>=0 { line=line[:end] }
        return strings.trim_space(line)
    }
    return ""
}

compact_socket_label :: proc(a:^Editor,g:^e.Graph,n:^e.Node,s:e.Socket,output:bool,width:f32,size:i32) -> string {
    if s.kind==.Execution { return s.name }
    if !output && s.has_default && !node_input_linked(g,n,s.id,a) {
        value:=s.default_value
        if s.type_name=="string" { value=fmt.tprintf("%q",value) }
        return fmt.tprintf("%s = %s",s.name,value)
    }
    label:=fmt.tprintf("%s: %s",s.name,s.type_name)
    if gfx.measure(ui_font,label,f32(size)).x<=width { return label }
    return s.name if s.name!="" else s.type_name
}

draw_compact_card :: proc(a:^Editor,g:^e.Graph,n:^e.Node,r:gfx.Rectangle,title:string) {
    z:=g.zoom; pad:=6*z; width:=r.width-2*pad
    title_size:=i32(max(10,16*z))
    detail:=compact_node_detail(n)
    first:=fit_text(title,width,title_size,heading_font)
    y:=r.y+4*z
    if !n.collapsed && detail=="" && first!=title && strings.has_suffix(first,"...") {
        // Use the second line for the rest of a long procedure name.
        first=first[:len(first)-3]
        detail=title[len(first):]
    } else if detail=="" || n.collapsed { y=r.y+9*z }
    gfx.draw_text(heading_font,first,{r.x+pad,y},f32(title_size),ink)
    if n.collapsed { return }
    small:=i32(max(9,14*z))
    if detail!="" && z>=0.42 { draw_text(fit_text(detail,width,small),r.x+pad,r.y+22*z,small,ink) }
    badges:[]^e.State_Parameter
    if a.state_explorer.build!=nil && (n.kind==.Entry || procedure_root_view(a)) {
        badges=state_input_badges(a,state_graph_procedure(a,n))
    }
    for output in ([2]bool{false,true}) {
        input_index:=0
        sockets:=n.inputs[:] if !output else n.outputs[:]
        for s in sockets {
            p:=socket_position(a,g,n,s.id,output); tint:=socket_color(s)
            radius:=max(2,4.5*z)
            if s.kind==.Execution { gfx.fill_rect({p.x-radius,p.y-radius,2*radius,2*radius},tint) }
            else { gfx.connector_dot(p,radius,arrow_width(z,false)+1.5,tint) }
            route:=s.kind==.Execution && len(n.branch_arms)>0 && (output || e.inline_loop(n) && s.name=="Repeat")
            if z<0.62 && !(route && z>=0.4) { continue }
            font:=i32(max(9,13*z)); available:=r.width-18*z
            text:=compact_socket_label(a,g,n,s,output,available,font)
            if s.kind==.Value && output==(n.kind==.Entry) {
                if input_index<len(badges) && badges[input_index]!=nil { text=state_socket_label(s.name,badges[input_index].effect) }
                input_index+=1
            }
            label:=fit_text(text,available,font)
            x:=p.x+8*z
            if output { x=p.x-8*z-gfx.measure(ui_font,label,f32(font)).x }
            draw_text(label,x,p.y-gfx.measure(ui_font,label,f32(font)).y/2,font,ink)
        }
    }
    draw_folded_stores(a,g,n)
}

draw_compact_hover :: proc(a:^Editor,g:^e.Graph) {
    mouse:=gfx.mouse_position()
    if !gfx.contains(mouse,a.canvas) || graph_sidebar_blocks_canvas(a,mouse) { return }
    id:=node_at(a,g,mouse)
    // The outer half of a socket extends beyond its card's hit rectangle.
    if id==0 {
        reach:=max(2,4*g.zoom)
        id=node_at(a,g,{mouse.x+reach,mouse.y})
        if id==0 { id=node_at(a,g,{mouse.x-reach,mouse.y}) }
    }
    n:=canvas_node_by_id(a,g,id); if n==nil { return }
    title:=node_display_title(a,n); detail:=compact_node_detail(n)
    if detail!="" { title=fmt.tprintf("%s · %s",title,detail) }
    if !n.collapsed {
        folded:=canvas_folded_owner(a,g,id)!=0
        socket_found:
        for output in ([2]bool{false,true}) {
            sockets:=n.inputs[:] if !output else n.outputs[:]
            for s in sockets {
                if folded && (!output || s.kind!=.Value) { continue }
                p:=socket_position(a,g,n,s.id,output)
                if abs(p.y-mouse.y)>6*g.zoom { continue }
                direction:="Output" if output else "Input"
                kind:="execution" if s.kind==.Execution else s.type_name
                title=fmt.tprintf("%s · %s %s (%s)",title,direction,s.name,kind)
                break socket_found
            }
        }
    }
    width:=min(a.canvas.width-12,gfx.measure(ui_font,title,14).x+18)
    if width<20 { return }
    box:=gfx.Rectangle{a.canvas.x+6,a.canvas.y+a.canvas.height-32,width,26}
    gfx.fill_rect(box,{17,24,33,248}); gfx.outline(box,1,{65,82,99,255})
    draw_text(fit_text(title,width-14,14),box.x+7,box.y+4,14,ink)
}
