package main

import "core:fmt"
import "core:path/filepath"
import "core:slice"
import gfx "../desktop"
import e "../engine"

Package_Import :: struct {
    file:int,
    broken:bool,
}

// The projection merges imports by package pair. Recover the visible file
// rows once per projection, keeping repeated aliases in one file together.
index_package_imports :: proc(a:^Editor) {
    Pair :: struct { from,to:string }
    Edge :: struct { from,to:e.Id }
    by_id:=make(map[e.Id]string,context.temp_allocator)
    links:=make(map[Pair]Edge,context.temp_allocator)
    for node in a.view.nodes { by_id[node.id]=node.callee }
    for link in a.view.links {
        links[{by_id[link.from_node],by_id[link.to_node]}]={link.from_node,link.to_node}
    }
    Site :: struct { edge:Edge, file:int }
    seen:=make(map[Site]int,context.temp_allocator)
    for rel in a.catalog.relations {
        if rel.kind!=.Import { continue }
        edge,visible:=links[{rel.from_key,rel.to_key}]
        if !visible || edge.from not_in a.package_cards { continue }
        card:=&a.package_cards[edge.from]
        file,found:=slice.binary_search(card.files[:],filepath.base(rel.source.file))
        if !found { continue }
        if card.imports==nil { card.imports=make(map[e.Id][dynamic]Package_Import) }
        if edge.to not_in card.imports { card.imports[edge.to]={} }
        sites:=&card.imports[edge.to]
        key:=Site{edge,file}
        broken:=rel.unresolved || rel.conditional
        if i,exists:=seen[key]; exists {
            sites^[i].broken=sites^[i].broken || broken
        } else {
            seen[key]=len(sites^)
            append(sites,{file,broken})
        }
    }
    for node in a.view.nodes {
        card:=a.package_cards[node.id]
        for target,sites in card.imports {
            slice.sort_by(sites[:],proc(a,b:Package_Import)->bool { return a.file<b.file })
            if target not_in a.package_cards { continue }
            dest:=&a.package_cards[target]
            for site in sites {
                path:=card.files[site.file]
                if node.value!="" && node.value!="." { path=e.cat(node.value,"/",path) }
                append(&dest.importers,path)
            }
        }
    }
    for _,card in a.package_cards { slice.sort(card.importers[:]) }
}

Package_Arrow_Layer :: enum { Normal, Incoming, Preview, Outgoing }

Package_Arrow :: struct {
    origin,exit,start:gfx.Vector2,
    target:gfx.Rectangle,
    shape:Relationship_Arrow,
    color:gfx.Color,
    layer:Package_Arrow_Layer,
    summary,broken:bool,
}

// Leave the row horizontally when it faces the target. For inner columns
// use the space between filenames and turn below the card, clear of text.
package_arrow :: proc(source,target:gfx.Rectangle,card:Package_Card,file:int,zoom:f32,slot:=0,count:=1) -> Package_Arrow {
    column:=file/card.rows
    row:=file%card.rows
    right:=target.x+target.width/2>=source.x+source.width/2
    side:=f32(1) if right else f32(-1)
    y:=source.y+(PACKAGE_FILES_TOP+(f32(row)+0.5)*PACKAGE_ROW_HEIGHT)*zoom
    x:=source.x+f32(column)*PACKAGE_COLUMN_WIDTH*zoom
    if right { x+=PACKAGE_COLUMN_WIDTH*zoom }
    origin:=gfx.Vector2{x-side*6*zoom,y}
    start:=gfx.Vector2{x,y}
    exit:=start
    tip:=gfx.Vector2{target.x,target.y+target.height*f32(slot+1)/f32(count+1)}
    if !right { tip.x+=target.width }
    direction:=gfx.Vector2{side,0}
    departure:=direction
    head:=clamp(12*zoom,f32(5),18)
    inner:=column+1<(len(card.files)+card.rows-1)/card.rows if right else column>0
    if inner {
        exit.y=source.y+source.height+14*zoom
        start=exit
        start.x=source.x+source.width if right else source.x
    }
    gap:=(tip.x-start.x)*side
    bend:=max(18*zoom,gap*0.45)
    shaft:=start
    if gap<0 {
        // Vertically stacked cards use the same outside edge on both ends.
        tip.x=target.x+target.width if right else target.x
        direction=-departure
        bend=max(32*zoom,abs(tip.x-start.x)+24*zoom)
    } else if gap>PACKAGE_COLUMN_WIDTH*zoom && abs(target.y-source.y)<max(source.height,target.height) {
        // A direct curve to a distant column can disappear behind the
        // neighboring package. Run along the space below the row instead.
        shaft.x=tip.x-side*52*zoom
        shaft.y=max(source.y+source.height,target.y+target.height)+(5+12*f32(slot+1)/f32(count+1))*zoom
        bend=22*zoom
    }
    base:=tip-direction*head
    shape:=Relationship_Arrow{shaft,shaft+departure*bend,base-direction*bend,base,tip,direction,head}
    return {origin=origin,exit=exit,start=start,target=target,shape=shape}
}

draw_package_arrow :: proc(a:^Editor,g:^e.Graph,arrow:Package_Arrow) {
    if arrow.layer!=.Normal { gfx.outline(arrow.target,max(f32(2),2*g.zoom),arrow.color) }
    buffer:gfx.Curve_Buffer = ---
    approach:[]gfx.Vector2
    if arrow.start!=arrow.shape.start {
        turn:=arrow.shape.direction*24*g.zoom
        corner:=gfx.Vector2{arrow.start.x+turn.x*2,arrow.shape.start.y}
        approach=gfx.cubic_points(&buffer,arrow.start,arrow.start+turn,corner-turn,corner)
    }
    draw_arrow_shape(a,g,arrow.shape,arrow.color,"",arrow.layer!=.Normal,arrow.broken && (arrow.layer==.Preview || arrow.layer==.Outgoing),approach)
}

// Shade each file once, even when it has no imports or several arrows.
shade_package_file :: proc(a:^Editor,g:^e.Graph,target:Package_Target,color:gfx.Color) {
    if target.id==0 || target.file<0 { return }
    card,ok:=a.package_cards[target.id]
    if !ok || target.file>=len(card.files) { return }
    node:=canvas_node_by_id(a,g,target.id)
    if node==nil || node.collapsed { return }
    r:=node_rect(a,g,node)
    x:=r.x+f32(target.file/card.rows)*PACKAGE_COLUMN_WIDTH*g.zoom
    y:=r.y+(PACKAGE_FILES_TOP+f32(target.file%card.rows)*PACKAGE_ROW_HEIGHT)*g.zoom
    tint:=color; tint.a=42
    gfx.fill_rect({x,y,PACKAGE_COLUMN_WIDTH*g.zoom,PACKAGE_ROW_HEIGHT*g.zoom},tint)
}

draw_package_origins :: proc(a:^Editor,g:^e.Graph,arrows:[]Package_Arrow,hover:Package_Target) {
    zoom:=g.zoom
    if hover!=a.pinned_imports { shade_package_file(a,g,hover,RELATIONSHIP_COLORS[.Import]) }
    shade_package_file(a,g,a.pinned_imports,OUTGOING_ARROW_COLOR)
    for layer in Package_Arrow_Layer { for arrow in arrows {
        if arrow.layer!=layer { continue }
        if layer!=.Normal {
            if !arrow.summary && layer==.Incoming {
                x:=arrow.exit.x
                if arrow.origin.x<x { x-=PACKAGE_COLUMN_WIDTH*zoom }
                tint:=arrow.color; tint.a=42
                gfx.fill_rect({x,arrow.origin.y-PACKAGE_ROW_HEIGHT*zoom/2,PACKAGE_COLUMN_WIDTH*zoom,PACKAGE_ROW_HEIGHT*zoom},tint)
            }
            draw_package_arrow(a,g,arrow)
        }
        if arrow.summary || arrow.origin.y>a.canvas.y+a.canvas.height || arrow.exit.y<a.canvas.y { continue }
        width:=arrow_width(zoom,arrow.layer!=.Normal)
        corner:=gfx.Vector2{arrow.exit.x,arrow.origin.y}
        gfx.stroke_path({arrow.origin,corner,arrow.exit,arrow.start},width,arrow.color)
        gfx.connector_dot(arrow.origin,max(f32(2),3.5*zoom),width,arrow.color)
    } }
}

Package_Target :: struct {
    id:e.Id,
    file:int, // -1 selects the package and all incoming imports.
}

package_hover :: proc(a:^Editor,g:^e.Graph,mouse:gfx.Vector2) -> Package_Target {
    if !relation_view(a) || len(a.package_cards)==0 || a.popup!=.None || a.moving || a.grab { return {} }
    if !gfx.contains(mouse,a.canvas) { return {} }
    id:=node_at(a,g,mouse)
    card,ok:=a.package_cards[id]
    if !ok { return {} }
    node:=canvas_node_by_id(a,g,id)
    if node.collapsed { return {id,-1} }
    return {id,package_file_index_at(card,screen_to_world(a,g,mouse)-node.position)}
}

collect_package_arrows :: proc(a:^Editor,g:^e.Graph,from,to:^e.Node,link:e.Link,card:Package_Card,hover:Package_Target,arrows:^[dynamic]Package_Arrow) {
    pin:=a.pinned_imports
    focus:=pin if pin.id!=0 else hover
    incoming:=focus.id==to.id && focus.file<0
    package_selected:=pin.id==from.id && pin.file<0
    source,target:=node_rect(a,g,from),node_rect(a,g,to)
    sites:=card.imports[to.id]
    style :: proc(arrow:^Package_Arrow,focused,incoming,preview,outgoing:bool) {
        arrow.color=RELATIONSHIP_COLORS[.Uncertain] if arrow.broken else RELATIONSHIP_COLORS[.Import]
        if outgoing { arrow.layer=.Outgoing; arrow.color=OUTGOING_ARROW_COLOR }
        else if preview { arrow.layer=.Preview; arrow.color=RELATIONSHIP_COLORS[.Import] }
        else if incoming { arrow.layer=.Incoming }
        else if focused { arrow.color.a=60 }
    }
    if from.collapsed || len(sites)==0 {
        shape:=relationship_arrow_shape(a,g,from,to,link)
        arrow:=Package_Arrow{shape=shape,start=shape.start,target=target,summary=true,broken=link.broken}
        outgoing:=package_selected
        if pin.id==from.id && pin.file>=0 {
            // Folding a pinned file still shows its outgoing package links.
            for site in sites { if site.file==pin.file { outgoing=true; break } }
        }
        style(&arrow,focus.id!=0,incoming,false,outgoing)
        append(arrows,arrow)
        return
    }
    for site,slot in sites {
        arrow:=package_arrow(source,target,card,site.file,g.zoom,slot,len(sites))
        arrow.broken=site.broken
        file:=Package_Target{from.id,site.file}
        style(&arrow,focus.id!=0,incoming,hover==file,package_selected || pin==file)
        append(arrows,arrow)
    }
}

IMPORTER_ROW_HEIGHT :: 20

importer_rows :: proc(a:^Editor) -> int {
    return clamp(int((a.canvas.height-86)/IMPORTER_ROW_HEIGHT),1,12)
}

scroll_package_importers :: proc(a:^Editor,g:^e.Graph,mouse:gfx.Vector2,wheel:f32) -> bool {
    hover:=package_hover(a,g,mouse)
    if hover.id==0 || hover.file>=0 { return false }
    card:=&a.package_cards[hover.id]
    limit:=len(card.importers)-importer_rows(a)
    if limit<=0 { return false }
    step:=max(1,int(abs(wheel)*3))
    card.importer_scroll=clamp(card.importer_scroll+(step if wheel<0 else -step),0,limit)
    return true
}

// Show paths even when the importing cards are collapsed or outside the viewport.
draw_package_importers :: proc(a:^Editor,g:^e.Graph,node:^e.Node,card:Package_Card) {
    rect:=node_rect(a,g,node)
    count:=len(card.importers)
    rows:=clamp(count,1,importer_rows(a))
    first:=clamp(card.importer_scroll,0,max(0,count-rows))
    directory:=package_directory_label(node)
    show_path:=node.collapsed && (g.zoom<0.4 || gfx.measure(ui_font,directory,f32(i32(max(9,13*g.zoom)))).x>rect.width-24*g.zoom)
    width:=min(f32(340),a.canvas.width-20)
    if show_path { width=min(a.canvas.width-20,max(width,gfx.measure(ui_font,directory,14).x+24)) }
    height:=f32(42+rows*IMPORTER_ROW_HEIGHT)
    if count>rows { height+=22 }
    if show_path { height+=IMPORTER_ROW_HEIGHT }
    x:=clamp(rect.x,a.canvas.x+10,a.canvas.x+a.canvas.width-width-10)
    y:=rect.y-height-10
    if y<a.canvas.y+10 { y=min(rect.y+rect.height+10,a.canvas.y+a.canvas.height-height-10) }
    box:=gfx.Rectangle{x,y,width,height}
    gfx.fill_rect(box,{15,21,30,248})
    gfx.outline(box,1,RELATIONSHIP_COLORS[.Import])
    title:=fmt.tprintf("%s · Imported by %d files",node.name,count)
    if count==1 { title=fmt.tprintf("%s · Imported by 1 file",node.name) }
    if count==0 { title=node.name }
    gfx.draw_text(heading_font,fit_text(title,width-24,15,heading_font),{x+12,y+9},15,ink)
    top:=y+33
    if show_path {
        draw_text(fit_text(directory,width-24,14),x+12,top,14,muted)
        top+=IMPORTER_ROW_HEIGHT
    }
    if count==0 { draw_text("No importing files in this view",x+12,top,14,muted) }
    for path,i in card.importers[first:min(first+rows,count)] {
        label:=path
        if gfx.measure(ui_font,path,14).x>width-24 { label=fmt.tprintf("…/%s",filepath.base(path)) }
        draw_text(fit_text(label,width-24,14),x+12,top+f32(i)*IMPORTER_ROW_HEIGHT,14,ink)
    }
    if count>rows {
        hint:=fmt.tprintf("%d–%d of %d   ·   Shift + wheel to scroll",first+1,first+rows,count)
        draw_text(fit_text(hint,width-24,13),x+12,y+height-24,13,muted)
    }
}
