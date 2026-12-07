package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import gfx "../desktop"
import e "../engine"

PACKAGE_COLUMN_WIDTH :: 280
PACKAGE_ROW_HEIGHT :: 24
PACKAGE_FILES_TOP :: 64
PACKAGE_FILENAME_WIDTH :: PACKAGE_COLUMN_WIDTH-46

Package_Card :: struct {
    files: [dynamic]string,
    imports: map[e.Id][dynamic]Package_Import, // Destination package to source rows.
    importers: [dynamic]string, // Visible source paths, including files in collapsed cards.
    importer_scroll:int,
    rows: int,
    size: e.Vec2,
}

// Use physical files, including ones with no indexed declarations. The
// directory identifies a package even when two packages share a name.
prepare_package_cards :: proc(a:^Editor) {
    context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.package_cards=make(map[e.Id]Package_Card)
    packages:=make(map[string]e.Id,context.temp_allocator)
    for node in a.view.nodes {
        if node.type_name!="Package" { continue }
        packages[strings.trim_suffix(node.callee,"::package")]=node.id
        a.package_cards[node.id]={files=make([dynamic]string)}
    }
    for file in a.catalog.files {
        context.allocator=context.temp_allocator
        id,visible:=packages[e.canonical_path(filepath.dir(file.fullpath))]
        if !visible { continue }
        if !a.include_tests && e.source_is_test(file.fullpath,a.catalog.root,a.catalog.test_scope) { continue }
        if !a.show_inactive {
            active,known:=a.catalog.file_activity[file]
            if !known { active=e.file_active(file,&a.project.config) }
            if !active { continue }
        }
        card:=&a.package_cards[id]
        append(&card.files,filepath.base(file.fullpath))
    }
    for _,&card in a.package_cards {
        slice.sort(card.files[:])
        count:=len(card.files)
        columns:=max(1,int(math.ceil(math.sqrt(f32(count)/18))))
        card.rows=max(1,(count+columns-1)/columns)
        card.size={f32(columns)*PACKAGE_COLUMN_WIDTH,PACKAGE_FILES_TOP+f32(card.rows)*PACKAGE_ROW_HEIGHT+10}
    }

    index_package_imports(a)

    // Keep the import graph's left-to-right ordering around a focus.
    members:=make([]int,len(a.view.nodes),context.temp_allocator)
    positions:=make([]e.Vec2,len(members),context.temp_allocator)
    for &index,i in members { index=i }
    _=layout_package_cards(&a.view,a.package_cards,members,positions)
    for &node,i in a.view.nodes { node.position=positions[i] }
}

package_column :: proc(node:^e.Node) -> f32 {
    if origin,ok:=node.layout_origin.(e.Vec2); ok { return origin.x }
    return node.position.x
}

// Stack each column independently so a long file list only pushes down
// packages in its own column. Reserve the expanded size even when folded.
layout_package_cards :: proc(g:^e.Graph,cards:map[e.Id]Package_Card,members:[]int,positions:[]e.Vec2) -> e.Vec2 {
    context.allocator=context.temp_allocator
    Column :: struct { width, bottom, x:f32 }
    columns:=make(map[f32]Column)
    order:[dynamic]f32
    for index in members {
        node:=&g.nodes[index]
        x:=package_column(node)
        if x not_in columns { append(&order,x); columns[x]={} }
        size:=relationship_card_size(node,cards,false)
        column:=&columns[x]
        column.width=max(column.width,size.x)
        positions[index].y=column.bottom
        column.bottom+=size.y+38
    }
    slice.sort(order[:])
    bounds:e.Vec2
    for x in order {
        column:=&columns[x]
        column.x=bounds.x
        bounds.x+=column.width+60
        bounds.y=max(bounds.y,column.bottom-38)
    }
    for index in members { positions[index].x=columns[package_column(&g.nodes[index])].x }
    return {bounds.x-60,bounds.y}
}

draw_package_files :: proc(a:^Editor,n:^e.Node,card:Package_Card,r:gfx.Rectangle,zoom:f32,detail:gfx.Color) {
    small:=i32(max(9,13*zoom))
    count:=fmt.tprintf("%d files",len(card.files))
    if len(card.files)==1 { count="1 file" }
    width:=r.width-24*zoom
    count_width:=gfx.measure(ui_font,count,f32(small)).x
    draw_text(count,r.x+r.width-12*zoom-count_width,r.y+40*zoom,small,detail)
    draw_text(fit_text(n.value,max(0,width-count_width-10*zoom),small),r.x+12*zoom,r.y+40*zoom,small,detail)
    gfx.line({r.x+10*zoom,r.y+59*zoom},{r.x+r.width-10*zoom,r.y+59*zoom},1,{69,84,95,255})
    for name,i in card.files {
        x:=r.x+(12+f32(i/card.rows)*PACKAGE_COLUMN_WIDTH)*zoom
        y:=r.y+(PACKAGE_FILES_TOP+f32(i%card.rows)*PACKAGE_ROW_HEIGHT)*zoom
        if y+PACKAGE_ROW_HEIGHT*zoom<a.canvas.y || y>a.canvas.y+a.canvas.height { continue }
        icon:=16*zoom
        draw_catalog_glyph(FILE_GLYPH,{x,y+4*zoom},icon)
        draw_text(fit_text(name,PACKAGE_FILENAME_WIDTH*zoom,small),x+22*zoom,y+(PACKAGE_ROW_HEIGHT*zoom-f32(small))/2,small,ink)
    }
}

package_file_index_at :: proc(card:Package_Card,local:e.Vec2) -> int {
    if local.x<0 || local.x>=card.size.x || local.y<PACKAGE_FILES_TOP { return -1 }
    row:=int((local.y-PACKAGE_FILES_TOP)/PACKAGE_ROW_HEIGHT)
    index:=int(local.x/PACKAGE_COLUMN_WIDTH)*card.rows+row
    if row>=card.rows || index>=len(card.files) { return -1 }
    return index
}

package_file_at :: proc(card:Package_Card,local:e.Vec2) -> string {
    index:=package_file_index_at(card,local)
    return card.files[index] if index>=0 else ""
}

draw_package_file_hover :: proc(a:^Editor,card:Package_Card,local:e.Vec2,mouse:gfx.Vector2,zoom:f32) {
    name:=package_file_at(card,local)
    if name=="" { return }
    small:=i32(max(9,13*zoom))
    if zoom>=0.4 && gfx.measure(ui_font,name,f32(small)).x<=PACKAGE_FILENAME_WIDTH*zoom { return }
    width:=min(gfx.measure(ui_font,name,14).x+24,a.canvas.width-20)
    x:=clamp(mouse.x+16,a.canvas.x+10,a.canvas.x+a.canvas.width-width-10)
    y:=clamp(mouse.y+18,a.canvas.y+10,a.canvas.y+a.canvas.height-44)
    gfx.fill_rect({x,y,width,34},{15,21,30,250})
    draw_text(fit_text(name,width-24,14),x+12,y+10,14,ink)
}

// A package and all of its files share one canvas node. Match both clicks
// to the same row before opening a file, and leave the header for package navigation.
package_card_click :: proc(a:^Editor,g:^e.Graph,node:^e.Node,release:gfx.Vector2,clicks:u8) {
    card:=a.package_cards[node.id]
    local:=screen_to_world(a,g,release)-node.position
    file:=package_file_index_at(card,local)
    if file!=package_file_index_at(card,screen_to_world(a,g,a.drag_start)-node.position) {
        a.click_node=0
        return
    }
    target:=Package_Target{node.id,file}
    double_click:=clicks==2 && a.click_node==node.id && a.pinned_imports==target
    a.pinned_imports=target
    if !double_click { a.click_node=node.id; return }
    a.click_node=0
    if file<0 { enter_selected(a,g,false); return }
    name:=card.files[file]
    directory:=strings.trim_suffix(node.callee,"::package")
    path,err:=filepath.join({directory,name},context.temp_allocator)
    if err==nil { request_source_file_tab(a,{file=path,line=1}) }
}
