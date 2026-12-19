package ui

import "core:mem"
import "core:slice"

// Pieces borrow strings from one immutable parsed document. Only geometry
// changes on resize. No frame arena strings or viewport coordinates survive.
Markdown_Piece :: struct {
    rect:Rect,
    text,link:string,
    font:Font,
    color:Color,
    corner:i32,
}
Markdown_Layout :: struct {
    pieces:[dynamic]Markdown_Piece,
    line_y:[dynamic]i32,
    extent:Vec2,
    width,max_height:i32,
    scale:f32,
    fonts:Markdown_Fonts,
    style:Style,
    lines:rawptr,
}

markdown_layout_destroy :: proc(cache:^Markdown_Layout) {
    delete(cache.pieces)
    delete(cache.line_y)
    cache^={}
}

markdown_box :: proc(cache:^Markdown_Layout,r:Rect,color:Color,corner:i32=0) {
    append(&cache.pieces,Markdown_Piece{rect=r,color=color,corner=corner})
}

markdown_label :: proc(c:^Context,cache:^Markdown_Layout,font:Font,text:string,pos:Vec2,color:Color,link:="",width:i32=0) {
    r:=Rect{pos.x,pos.y,width,c.text_height(font)}
    append(&cache.pieces,Markdown_Piece{rect=r,text=text,font=font,color=color,link=link})
}

// The caller owns the cache for the lifetime of the document, including
// any fenced-code colors. Reuse the same allocations on width changes.
markdown_layout :: proc(c:^Context,cache:^Markdown_Layout,doc:Markdown_Document,fonts:Markdown_Fonts,width:i32,scale:f32,allocator:mem.Allocator) {
    if cache.pieces.allocator.procedure!=nil && cache.width==width && cache.lines==rawptr(raw_data(doc.lines)) &&
       cache.scale==scale && cache.fonts==fonts && cache.style==c.style { return }
    if cache.pieces.allocator.procedure==nil {
        cache.pieces=make([dynamic]Markdown_Piece,allocator=allocator)
        cache.line_y=make([dynamic]i32,allocator=allocator)
    }
    clear(&cache.pieces)
    resize(&cache.line_y,len(doc.lines))
    cache.lines=rawptr(raw_data(doc.lines))
    cache.width=width; cache.fonts=fonts; cache.style=c.style; cache.scale=scale
    cache.extent={}; cache.max_height=0
    markdown_blocks(c,cache,doc,fonts)
    // Table columns and inline decorations can be emitted out of order.
    // Preserve paint order within each horizontal band.
    slice.stable_sort_by(cache.pieces[:],proc(a,b:Markdown_Piece)->bool { return a.rect.y<b.rect.y })
    for item in cache.pieces { cache.max_height=max(cache.max_height,item.rect.h) }
}

// Binary-search to the first potentially visible piece. The regular draw
// helpers copy visible text so navigation may release the document immediately.
markdown_draw :: proc(c:^Context,cache:^Markdown_Layout,interactive:=false) -> (hovered,clicked:string) {
    layout:=get_layout(c)
    body:=layout.body
    layout.extent.x=max(layout.extent.x,cache.extent.x)
    layout.extent.y=max(layout.extent.y,cache.extent.y)
    layout.next_row=layout.extent.y+c.style.spacing
    bounds:=clip(c)
    top:=bounds.y-body.y
    lo,hi:=0,len(cache.pieces)
    for lo<hi {
        mid:=(lo+hi)/2
        if cache.pieces[mid].rect.y+cache.max_height<=top { lo=mid+1 } else { hi=mid }
    }
    for item in cache.pieces[lo:] {
        r:=item.rect
        if r.y>=top+bounds.h { break }
        if r.y+r.h<=top { continue }
        r.x+=body.x; r.y+=body.y
        if item.text!="" {
            draw_text(c,item.font,item.text,{r.x,r.y},item.color)
            if interactive && item.link!="" {
                if hot(c,r) { hovered=item.link }
                if released_over(c,r) && contains(r,c.press_point) && c.press_root==c.root { clicked=item.link }
            }
        } else if item.corner>0 { draw_surface(c,r,item.color,item.corner) }
        else { draw_rect(c,r,item.color) }
    }
    return
}
