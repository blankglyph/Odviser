package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:path/filepath"
import e "../engine"
import gfx "../desktop"

FILE_FRAME_PAD :: 20
FILE_FRAME_HEADER :: 52
RELATION_CARD_HEIGHT :: 112

Relationship_File_Frame :: struct {
    name, directory: string,
    glyph: Catalog_Glyph,
    tint: gfx.Color,
    members: [dynamic]int, // Indices in this projection, in discovery order.
}

Relationship_File_Layout :: struct {
    frames: [dynamic]Relationship_File_Frame,
    positions: []e.Vec2,
    key: string,
    active: bool,
}

relationship_card_size :: proc(n:^e.Node,cards:map[e.Id]Package_Card,allow_collapse:=true) -> e.Vec2 {
    size:=e.Vec2{e.RELATION_NODE_WIDTH,RELATION_CARD_HEIGHT}
    if card,ok:=cards[n.id]; ok { size=card.size }
    if allow_collapse && n.collapsed { size.y=34 }
    return size
}

build_relationship_file_layout :: proc(g:^e.Graph, root,key:string,cards:map[e.Id]Package_Card) -> Relationship_File_Layout {
    result:=Relationship_File_Layout{positions=make([]e.Vec2,len(g.nodes)),key=fmt.aprintf("%s|file-frames",key)}
    // Package cards represent whole packages. An unresolved call may carry
    // a use-site location, but that is not its declaration's file.
    File_Kind :: enum { Source, Package, Unresolved }
    Identity :: struct { kind: File_Kind, path: string }
    indices:=make(map[Identity]int,context.temp_allocator)
    file_for_node:=make(map[e.Id]int,context.temp_allocator)
    palette:=[?]gfx.Color{{102,182,156,255},{111,164,212,255},{165,144,203,255},
                          {206,161,113,255},{107,179,191,255},{193,139,156,255}}
    for &node,i in g.nodes {
        identity:=Identity{.Source,node.source.file}
        if node.type_name=="Package" { identity={.Package,""} }
        else if node.source.file=="" || node.type_name=="Unresolved call" || node.type_name=="unresolved" { identity={.Unresolved,""} }
        index,found:=indices[identity]
        if !found {
            frame:Relationship_File_Frame
            display:=identity.path
            switch identity.kind {
            case .Source:
                frame.glyph=FILE_GLYPH
                if relative,ok:=e.relative_path(root,display); ok { display=relative }
                frame.name=filepath.base(display)
                frame.directory=filepath.dir(display)
                if frame.directory=="." { frame.directory="" }
            case .Package: frame.name="Packages"; frame.glyph=FOLDER_GLYPH
            case .Unresolved: frame.name="Unresolved"; frame.glyph=UNRESOLVED_GLYPH
            }
            frame.tint=palette[len(result.frames)%len(palette)]
            if identity.kind!=.Source { frame.tint={149,158,170,255} }
            index=len(result.frames)
            indices[identity]=index
            append(&result.frames,frame)
        }
        append(&result.frames[index].members,i)
        file_for_node[node.id]=index
    }

    // A file reached only through cross-file arrows needs a clear edge for
    // those arrows to land on. Keep small sets of such cards in one column.
    internal_links:=make([]bool,len(result.frames),context.temp_allocator)
    for link in g.links {
        from,from_ok:=file_for_node[link.from_node]
        to,to_ok:=file_for_node[link.to_node]
        if from_ok && to_ok && from==to { internal_links[from]=true }
    }

    // Pack the file frames in shelves. Both passes use the projection's
    // discovery order so the focused declaration stays in the first frame.
    Tile :: struct { columns:int, size:e.Vec2 }
    tiles:=make([]Tile,len(result.frames),context.temp_allocator)
    gap :: 60
    pitch:=e.Vec2{e.RELATION_NODE_WIDTH+52,RELATION_CARD_HEIGHT+38}
    area:f32
    for frame,i in result.frames {
        count:=len(frame.members)
        per_column:=f32(1) if internal_links[i] else f32(3)
        columns:=int(math.ceil(math.sqrt(f32(count)/per_column)))
        rows:=(count+columns-1)/columns
        size:=e.Vec2{2*FILE_FRAME_PAD+e.RELATION_NODE_WIDTH+f32(columns-1)*pitch.x,
                     FILE_FRAME_HEADER+FILE_FRAME_PAD+RELATION_CARD_HEIGHT+f32(rows-1)*pitch.y}
        if g.nodes[frame.members[0]].id in cards {
            size=layout_package_cards(g,cards,frame.members[:],result.positions)+e.Vec2{2*FILE_FRAME_PAD,FILE_FRAME_HEADER+FILE_FRAME_PAD}
            columns=0
        }
        tiles[i]={columns,size}
        area+=(size.x+gap)*(size.y+gap)
    }
    target_width:=math.sqrt(area*2)
    cursor:e.Vec2
    shelf_height:f32
    for frame,i in result.frames {
        tile:=tiles[i]
        if cursor.x>0 && cursor.x+tile.size.x/2>target_width {
            cursor={0,cursor.y+shelf_height+gap}
            shelf_height=0
        }
        for index,slot in frame.members {
            if tile.columns==0 {
                result.positions[index]+=cursor+e.Vec2{FILE_FRAME_PAD,FILE_FRAME_HEADER}
                continue
            }
            cell:=e.Vec2{f32(slot%tile.columns),f32(slot/tile.columns)}
            result.positions[index]=cursor+e.Vec2{FILE_FRAME_PAD,FILE_FRAME_HEADER}+cell*pitch
        }
        cursor.x+=tile.size.x+gap
        shelf_height=max(shelf_height,tile.size.y)
    }
    return result
}

projected_layout_key :: proc(a:^Editor) -> string {
    return a.relationship_files.key if a.relationship_files.active else a.view_key
}

apply_file_frame_positions :: proc(a:^Editor) {
    if a.relationship_files.key=="" {
        context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
        a.relationship_files=build_relationship_file_layout(&a.view,a.root,a.view_key,a.package_cards)
    }
    a.relationship_files.active=true
    for &node,i in a.view.nodes { node.position=a.relationship_files.positions[i] }
}

set_relationship_file_grouping :: proc(a:^Editor, grouped:bool) {
    if grouped==a.group_by_file || !relationship_controls_available(a,grouping=true) { return }
    if !a.viewing {
        a.group_by_file=grouped
        a.persistence.workspace_dirty=true
        return
    }
    cancel_canvas_gesture(a)
    store_view(a)
    a.group_by_file=grouped
    a.restored_layout={}
    a.persistence.workspace_dirty=true
    if grouped { apply_file_frame_positions(a) }
    else {
        a.relationship_files.active=false
        for &node in a.view.nodes { if origin,ok:=node.layout_origin.(e.Vec2); ok { node.position=origin } }
    }
    if !e.apply_layout(&a.project,projected_layout_key(a),&a.view) { frame_relationship_view(a,a.relation_focus) }
}

file_frame_rect :: proc(a:^Editor,g:^e.Graph,frame:^Relationship_File_Frame) -> gfx.Rectangle {
    first:=g.nodes[frame.members[0]].position
    lo,hi:=first,first
    for index in frame.members {
        node:=&g.nodes[index]
        lo.x=min(lo.x,node.position.x); lo.y=min(lo.y,node.position.y)
        end:=node.position+relationship_card_size(node,a.package_cards)
        hi.x=max(hi.x,end.x); hi.y=max(hi.y,end.y)
    }
    top:=world_to_screen(a,g,lo-e.Vec2{FILE_FRAME_PAD,FILE_FRAME_HEADER})
    bottom:=world_to_screen(a,g,hi+e.Vec2{FILE_FRAME_PAD,FILE_FRAME_PAD})
    return {top.x,top.y,bottom.x-top.x,bottom.y-top.y}
}

Relationship_File_Header :: struct {
    frame:^Relationship_File_Frame,
    rect:gfx.Rectangle,
    tint:gfx.Color,
}

draw_relationship_file_frames :: proc(a:^Editor,g:^e.Graph) -> []Relationship_File_Header {
    headers:=make([dynamic]Relationship_File_Header,allocator=context.temp_allocator)
    mouse:=gfx.mouse_position()
    for &frame in a.relationship_files.frames {
        r:=file_frame_rect(a,g,&frame)
        if !gfx.overlaps(r,a.canvas) { continue }
        tint:=frame.tint; tint.a=44
        gfx.fill_rect(r,tint)
        header:=r; header.height=(FILE_FRAME_HEADER-5)*g.zoom
        tint.a=68 if gfx.contains(mouse,header) else 36
        if gfx.overlaps(header,a.canvas) {
            append(&headers,{&frame,header,tint})
        }
        tint.a=164; gfx.outline(r,max(f32(1),g.zoom),tint)
    }
    return headers[:]
}

// Paint the translucent header over the wires, then draw the icon and text.
draw_relationship_file_headers :: proc(headers:[]Relationship_File_Header,zoom:f32) {
    for header in headers {
        frame:=header.frame
        r:=header.rect
        inset:=max(f32(1),zoom)
        gfx.fill_rect({r.x+inset,r.y+inset,r.width-2*inset,r.height-inset},header.tint)
        if r.height<11 { continue }
        detail:=frame.directory!="" && r.height>=28
        size:=i32(clamp(19*zoom,9,32))
        small:=i32(clamp(13*zoom,9,23))
        pad:=FILE_FRAME_PAD*zoom
        icon_size:=min(r.height-2,clamp(22*zoom,10,36))
        icon_x:=r.x+pad
        text_x:=icon_x+icon_size+7*zoom
        width:=max(0,r.x+r.width-pad-text_x)
        title:=fit_text(frame.name,width,size,heading_font)
        path:=fit_text(frame.directory,width,small) if detail else ""
        draw_catalog_glyph(frame.glyph,{icon_x,r.y+(r.height-icon_size)/2},icon_size)
        y:=r.y+5*zoom if detail else r.y+(r.height-f32(size))/2
        gfx.draw_text(heading_font,title,{text_x,y},f32(size),ink)
        draw_text(path,text_x,r.y+28*zoom,small,ink)
    }
}

begin_file_frame_drag :: proc(a:^Editor,g:^e.Graph,mouse:gfx.Vector2) -> bool {
    for i:=len(a.relationship_files.frames)-1; i>=0; i-=1 {
        frame:=&a.relationship_files.frames[i]
        header:=file_frame_rect(a,g,frame); header.height=FILE_FRAME_HEADER*g.zoom
        if !gfx.contains(mouse,header) { continue }
        if a.move_positions==nil { a.move_positions=make(map[e.Id]e.Vec2) }
        clear(&a.move_positions)
        for index in frame.members {
            node:=&g.nodes[index]
            a.move_positions[node.id]=node.position
        }
        a.pending_click_node=0; a.click_node=0; a.last_mouse=mouse; a.moving=true; a.dirty=true
        return true
    }
    return false
}
