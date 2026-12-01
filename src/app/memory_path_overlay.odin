package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"

// A graph tab opened from a memory path marks every node that holds a step
// of that path, so the lifecycle reads inside the procedure's own structure.
Memory_Path_Node :: struct { node:e.Id, steps:[dynamic]int } // zero-based steps, in path order

// The procedure graph's nodes for the active tab's path, in order of each
// node's first step. Steps without a covering node are left out.
memory_path_nodes :: proc(a:^Editor,g:^e.Graph,allocator:=context.temp_allocator) -> (nodes:[dynamic]Memory_Path_Node,path:e.Memory_Evidence,current:int,ok:bool) {
    nodes=make([dynamic]Memory_Path_Node,allocator)
    if g==nil || a.catalog==nil || a.tabs.active<0 || a.tabs.active>=len(a.tabs.items) || relation_view(a) { return }
    link:=a.tabs.items[a.tabs.active].path
    if !memory_path_current(a,link) { return }
    path=memory_selected_path(&a.cleanup_review,link.choice); current=link.step; ok=true
    for s,i in path.steps {
        if s.site.entry<0 || s.site.entry>=len(a.catalog.entries) || a.catalog.entries[s.site.entry].source!=a.body_source { continue }
        id:=cleanup_source_node(g,s.site.source)
        if id==0 { continue }
        if n:=canvas_node_by_id(a,g,id); n!=nil && !relation_view(a) {
            if owner:=canvas_folded_owner(a,g,id); owner!=0 { id=owner } // a folded store shows on its call
        }
        found:=false
        for &item in nodes { if item.node==id { append(&item.steps,i); found=true; break } }
        if !found {
            item:=Memory_Path_Node{node=id,steps=make([dynamic]int,allocator)}
            append(&item.steps,i); append(&nodes,item)
        }
    }
    return
}
// "3", "3–4" or "3, 7–8" for one node's steps.
memory_path_badge :: proc(steps:[]int) -> string {
    b:=strings.builder_make(context.temp_allocator)
    for i:=0;i<len(steps); {
        j:=i
        for j+1<len(steps) && steps[j+1]==steps[j]+1 { j+=1 }
        if i>0 { strings.write_string(&b,", ") }
        if j>i { fmt.sbprintf(&b,"%d–%d",steps[i]+1,steps[j]+1) } else { fmt.sbprintf(&b,"%d",steps[i]+1) }
        i=j+1
    }
    return strings.to_string(b)
}

draw_memory_path_overlay :: proc(a:^Editor,g:^e.Graph) {
    nodes,path,current,ok:=memory_path_nodes(a,g)
    if !ok { return }
    in_procedure:=0
    for item in nodes { in_procedure+=len(item.steps) }
    if len(nodes)>0 {
        // Join consecutive steps: emphasize the graph's own link when one
        // connects the two nodes, otherwise draw the path's own wire.
        by_step:=make(map[int]int,context.temp_allocator)
        for item,k in nodes { for s in item.steps { by_step[s]=k } }
        for s in 0..<len(path.steps)-1 {
            a_index,has_a:=by_step[s]; b_index,has_b:=by_step[s+1]
            if !has_a || !has_b || a_index==b_index { continue }
            from,to:=canvas_node_by_id(a,g,nodes[a_index].node),canvas_node_by_id(a,g,nodes[b_index].node)
            if from==nil || to==nil || !canvas_node_visible(a,g,from) || !canvas_node_visible(a,g,to) { continue }
            linked:=false
            for l in g.links {
                forward:=l.from_node==from.id && l.to_node==to.id; backward:=l.from_node==to.id && l.to_node==from.id
                if !forward && !backward { continue }
                p,q:=socket_position(a,g,canvas_node_by_id(a,g,l.from_node),l.from_socket,true),socket_position(a,g,canvas_node_by_id(a,g,l.to_node),l.to_socket,false)
                gfx.wire(p,q,max(f32(4),5*g.zoom),{108,198,174,150}); linked=true
            }
            if !linked {
                r,t:=node_rect(a,g,from),node_rect(a,g,to)
                p:=gfx.Vector2{r.x+r.width,r.y+r.height/2}; q:=gfx.Vector2{t.x,t.y+t.height/2}
                if t.x<r.x+r.width { p={r.x+r.width/2,r.y+r.height}; q={t.x+t.width/2,t.y} } // steps stacked in one column
                gfx.wire(p,q,max(f32(2.5),3*g.zoom),{108,198,174,110})
            }
        }
        for item in nodes {
            n:=canvas_node_by_id(a,g,item.node)
            if n==nil || !canvas_node_visible(a,g,n) { continue }
            r:=node_rect(a,g,n)
            selected:=false
            for s in item.steps { if s==current { selected=true } }
            gfx.outline({r.x-3,r.y-3,r.width+6,r.height+6},2 if selected else 1.5,{108,198,174,230} if selected else {108,198,174,120})
            label:=memory_path_badge(item.steps[:])
            size:=i32(14); width:=gfx.measure(ui_font,label,f32(size)).x+14
            badge:=gfx.Rectangle{r.x-8,r.y-12,width,20}
            tint:=memory_lifecycle_tint(&a.ui,path.steps[item.steps[0]].kind)
            if selected { gfx.fill_surface({badge.x-2,badge.y-2,badge.width+4,badge.height+4},6,ink) }
            gfx.fill_surface(badge,5,transmute(gfx.Color)tint)
            draw_text(label,badge.x+7,badge.y+2,size,{14,22,28,255})
        }
    }
    note:=fmt.tprintf("MEMORY PATH  /  %d of %d steps in this procedure",in_procedure,len(path.steps))
    if in_procedure==0 { note=fmt.tprintf("MEMORY PATH  /  none of its %d steps maps to a node in this procedure",len(path.steps)) }
    width:=gfx.measure(ui_font,note,13).x
    gfx.fill_surface({a.canvas.x+8,a.canvas.y+a.canvas.height-31,width+16,24},4,{16,23,29,235})
    draw_text(note,a.canvas.x+16,a.canvas.y+a.canvas.height-26,13,accent)
}
