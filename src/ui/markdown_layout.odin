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
    corner,triangle:i32, // Triangle indices start at one.
    image:bool,
    figure:i32, // One-based index into the owning layout.
}
// Optional desktop previews. The document owner supplies one stable slot per
// fence. The texture can be evicted independently of the measured dimensions.
Markdown_Figure :: struct {
    start,end:int,
    size:Vec2,
    texture,job:rawptr,
    failed:bool,
}

Markdown_Layout :: struct {
    figures:[]Markdown_Figure,
    dirty:bool,
    pieces:[dynamic]Markdown_Piece,
    line_y:[dynamic]i32,
    triangles:[dynamic][3]Vec2,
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
    delete(cache.triangles)
    cache^={}
}

markdown_box :: proc(cache:^Markdown_Layout,r:Rect,color:Color,corner:i32=0) {
    append(&cache.pieces,Markdown_Piece{rect=r,color=color,corner=corner})
}

markdown_label :: proc(c:^Context,cache:^Markdown_Layout,font:Font,text:string,pos:Vec2,color:Color,link:="",width:i32=0,image:=false) {
    r:=Rect{pos.x,pos.y,width,c.text_height(font)}
    append(&cache.pieces,Markdown_Piece{rect=r,text=text,font=font,color=color,link=link,image=image})
}

// The caller owns the cache for the lifetime of the document, including
// any fenced-code colors. Reuse the same allocations on width changes.
markdown_layout :: proc(c:^Context,cache:^Markdown_Layout,doc:Markdown_Document,fonts:Markdown_Fonts,width:i32,scale:f32,allocator:mem.Allocator) {
    if !cache.dirty && cache.pieces.allocator.procedure!=nil && cache.width==width && cache.lines==rawptr(raw_data(doc.lines)) &&
       cache.scale==scale && cache.fonts==fonts && cache.style==c.style { return }
    if cache.pieces.allocator.procedure==nil {
        cache.pieces=make([dynamic]Markdown_Piece,allocator=allocator)
        cache.triangles=make([dynamic][3]Vec2,allocator=allocator)
        cache.line_y=make([dynamic]i32,allocator=allocator)
    }
    cache.dirty=false
    clear(&cache.pieces)
    clear(&cache.triangles)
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
    tooltip:=""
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
        if item.figure!=0 {
            if texture:=cache.figures[item.figure-1].texture; texture!=nil {
                append(&c.commands,Draw_Item{Command_Image{texture,r},bounds})
            } else {
                draw_text(c,c.style.font,"Rendering diagram…",{r.x,r.y},c.style.colors[.SECONDARY_TEXT])
            }
        } else if item.triangle!=0 {
            if r.x>=bounds.x+bounds.w || r.x+r.w<=bounds.x { continue }
            points:=cache.triangles[item.triangle-1]
            for &point in points { point+=Vec2{body.x,body.y} }
            append(&c.commands,Draw_Item{Command_Triangle{points,item.color},bounds})
        } else if item.text!="" {
            draw_text(c,item.font,item.text,{r.x,r.y},item.color)
            if item.link!="" {
                if hot(c,r) {
                    tooltip=item.link
                    if interactive && !item.image { hovered=item.link }
                }
                if !interactive || item.image { continue }
                if released_over(c,r) && contains(r,c.press_point) && c.press_root==c.root { clicked=item.link }
            }
        } else if item.corner>0 { draw_surface(c,r,item.color,item.corner) }
        else { draw_rect(c,r,item.color) }
    }
    if tooltip!="" { markdown_tooltip(c,cache.fonts,tooltip,bounds) }
    return
}

// Paint last, inside the reader's clip, without contributing to scroll bounds.
markdown_tooltip :: proc(c:^Context,fonts:Markdown_Fonts,path:string,bounds:Rect) {
    font:=fonts.code
    line:=c.text_height(font)+2
    if bounds.w<40 || bounds.h<line+10 { return }
    limit:=min(520,bounds.w-18)
    // Short paths need no wrapping. Bound per-frame work on huge data URLs.
    end:=min(len(path),4096)
    for end>0 && end<len(path) && path[end]&0xc0==0x80 { end-=1 }
    single:=[1]Text_Line{{0,end}}
    rows:=single[:]
    w:=c.text_width(font,path[:end])
    if w>limit {
        rows=text_lines(c,path[:end],limit,font,fit=fonts.fit)
        rows=rows[:min(len(rows),int((bounds.h-10)/line))]
        w=limit
    }
    w=min(w+18,bounds.w)
    h:=i32(len(rows))*line+10
    x:=clamp(c.mouse_pos.x+10,bounds.x,bounds.x+bounds.w-w)
    y:=c.mouse_pos.y+18
    if y+h>bounds.y+bounds.h { y=max(bounds.y,c.mouse_pos.y-10-h) }
    draw_surface(c,{x,y,w,h},c.style.colors[.BORDER],5)
    draw_surface(c,{x+1,y+1,w-2,h-2},c.style.colors[.BASE],4)
    for row,i in rows {
        draw_text(c,font,path[row.start:row.end],{x+9,y+5+i32(i)*line},c.style.colors[.TEXT])
    }
}
