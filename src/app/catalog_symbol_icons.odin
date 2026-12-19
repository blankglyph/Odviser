package main

import "core:reflect"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Catalog_Glyph :: struct { icon:ui.Icon, color:ui.Color }

FILE_GLYPH       :: Catalog_Glyph{.FILE, {119,166,232,255}}
FOLDER_GLYPH     :: Catalog_Glyph{.FOLDER, {224,191,120,255}}
UNRESOLVED_GLYPH :: Catalog_Glyph{.UNRESOLVED, {242,158,147,255}}

catalog_symbol_icon :: proc(kind:e.Catalog_Kind) -> Catalog_Glyph {
    switch kind {
    case .Procedure: return {.PROCEDURE,{108,198,174,255}}
    case .Overload:  return {.OVERLOAD,{108,198,174,255}}
    case .Import:    return {.IMPORT,{119,166,232,255}}
    case .Type:      return {.TYPE,{178,145,225,255}}
    case .Constant:  return {.CONSTANT,{230,191,109,255}}
    case .Global:    return {.GLOBAL,{126,198,224,255}}
    case .Foreign:   return {.FOREIGN,{224,159,105,255}}
    case .Package:   return FOLDER_GLYPH
    }
    unreachable()
}

relationship_node_glyph :: proc(n:^e.Node) -> Catalog_Glyph {
    if kind,ok:=reflect.enum_from_name(e.Catalog_Kind,n.type_name); ok { return catalog_symbol_icon(kind) }
    return UNRESOLVED_GLYPH
}

// Explorer rows and canvas headers draw the same artwork on a 16-unit grid.
draw_catalog_glyph :: proc(glyph:Catalog_Glyph,origin:gfx.Vector2,size:f32) {
    Brush :: struct { origin:gfx.Vector2, scale:f32, color:gfx.Color }
    stroke :: proc(b:Brush,points:[]gfx.Vector2) {
        for i in 1..<len(points) { gfx.line(b.origin+points[i-1]*b.scale,b.origin+points[i]*b.scale,1.5*b.scale,b.color) }
    }
    box :: proc(b:Brush,r:gfx.Rectangle,filled:=true) {
        rect:=gfx.Rectangle{b.origin.x+r.x*b.scale,b.origin.y+r.y*b.scale,r.width*b.scale,r.height*b.scale}
        if filled { gfx.fill_rect(rect,b.color) } else { gfx.outline(rect,1.5*b.scale,b.color) }
    }
    b:=Brush{origin,size/16,transmute(gfx.Color)glyph.color}
    #partial switch glyph.icon {
    case .FOLDER:
        box(b,{1,3,6,3})
        box(b,{1,5,14,9})
        if glyph.color==FOLDER_GLYPH.color { b.color={204,165,86,255} }
        box(b,{2,8,12,5})
    case .MARKDOWN:
        box(b,{1,2.5,14,11},false)
        stroke(b,{{3.5,11},{3.5,5},{6,8.5},{8.5,5},{8.5,11}})
        stroke(b,{{12,5},{12,10.5}})
        stroke(b,{{10,8.5},{12,10.5},{14,8.5}})
    case .FILE:
        stroke(b,{{3.5,1.5},{9.5,1.5},{12.5,5.5},{12.5,14.5},{3.5,14.5},{3.5,1.5}})
        stroke(b,{{9.5,1.5},{9.5,5.5},{12.5,5.5}})
        box(b,{5,8,6,1})
        box(b,{5,11,5,1})
    case .UNRESOLVED:
        stroke(b,{{3.5,5},{4.5,3},{7,1.5},{10,2},{12,4},{12,6},{11,7.5},{8,9.5},{8,11.5}})
        box(b,{7,13,2,2})
    case .PROCEDURE,.OVERLOAD:
        box(b,{1,1,7,6},false)
        stroke(b,{{4.5,7},{4.5,12},{9,12}})
        box(b,{9,9,6,6},false)
        if glyph.icon==.OVERLOAD {
            stroke(b,{{10,4},{15,4}})
            stroke(b,{{12.5,1.5},{12.5,6.5}})
        }
    case .IMPORT:
        stroke(b,{{2,8},{11,8},{7,4}})
        stroke(b,{{11,8},{7,12}})
        stroke(b,{{11,2},{14,2},{14,14},{11,14}})
    case .FOREIGN:
        stroke(b,{{7,3},{2,3},{2,14},{13,14},{13,9}})
        stroke(b,{{7,9},{14,2},{9,2}})
        stroke(b,{{14,2},{14,7}})
    case .TYPE:
        stroke(b,{{8,1},{14,4.5},{14,11.5},{8,15},{2,11.5},{2,4.5},{8,1}})
        stroke(b,{{2,4.5},{8,8},{14,4.5}})
        stroke(b,{{8,8},{8,15}})
    case .CONSTANT:
        stroke(b,{{6.5,2},{4.5,14}})
        stroke(b,{{11.5,2},{9.5,14}})
        stroke(b,{{2,6},{14,6}})
        stroke(b,{{2,10},{14,10}})
    case .GLOBAL:
        stroke(b,{{6,2},{4,3},{4,6},{2,8},{4,10},{4,13},{6,14}})
        stroke(b,{{10,2},{12,3},{12,6},{14,8},{12,10},{12,13},{10,14}})
    }
}
