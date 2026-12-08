package main

import "core:fmt"
import "core:slice"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Allocator_Overlay :: struct {
    ready:bool, generation:int,
    index:e.Allocator_Context_Index,
    choices:map[int]e.Id,
}
allocator_index_ready :: proc(a:^Editor)->bool {
    v:=&a.cleanup_review
    return v.ready && v.catalog==a.catalog && v.tests==a.include_tests && !v.check_on_use
}
allocator_overlay_ready :: proc(a:^Editor)->bool {
    return a.allocator_overlay.ready && allocator_index_ready(a) && a.allocator_overlay.generation==a.cleanup_review.generation
}

// Between queries contain one chain, possibly with parallel call occurrences
// at each hop. Preserve the upstream choices when inspecting a later edge.
allocator_selected_path :: proc(a:^Editor)->(frames:[dynamic]e.Allocator_Frame,nodes:[dynamic]e.Id) {
    context.allocator=context.temp_allocator
    if !allocator_overlay_ready(a) { return }
    m:=&a.call_map; overlay:=&a.allocator_overlay; idx:=&a.cleanup_review.index
    path:[dynamic]e.Allocator_Hop
    current:=m.graph.nodes[0].id
    if a.call_query.mode!=.Between {
        for link in m.graph.links { if link.id==a.call_site { current=link.from_node; break } }
    }
    append(&nodes,current); append(&path,e.Allocator_Hop{entry=m.entries[current]})
    for _ in 0..<max(1,m.hops) {
        chosen:e.Link
        for link in m.graph.links {
            if link.from_node!=current { continue }
            if a.call_query.mode!=.Between || !m.found {
                if link.id==a.call_site { chosen=link; break }
                continue
            }
            if link.id==a.call_site { chosen=link; break }
            if m.entries[link.to_node]<0 { continue }
            if link.id==overlay.choices[m.entries[current]] { chosen=link; break }
            if chosen.id==0 { chosen=link }
        }
        if chosen.id==0 { break }
        site:=m.sites[chosen.id]; rel:=m.relations[site.relation]
        target:=m.entries[chosen.to_node]; call:=0
        calls:=overlay.index.calls[rel.source]
        for id in calls {
            targets:=idx.call_targets[id]
            if idx.call_sites[id].entry==site.caller && slice.contains(targets[:],target) {
                if call!=0 { call=0; break } // multiple modeled visits
                call=id
            }
        }
        current=chosen.to_node
        append(&nodes,current); append(&path,e.Allocator_Hop{target,call})
        if call==0 || a.call_query.mode!=.Between || !m.found { break }
    }
    frames=e.allocator_context_path(idx,&overlay.index,path[:])
    return
}

draw_allocator_overlay :: proc(a:^Editor,g:^e.Graph) {
    if g.zoom<0.42 { return }
    frames,nodes:=allocator_selected_path(a)
    for frame,i in frames {
        n:=e.node_by_id(g,nodes[i]); if n==nil { continue }
        r:=node_rect(a,g,n)
        tint:=gfx.Color{243,186,111,255} if frame.worker else accent
        y:=r.y+r.height+2
        resets,destroys:=0,0
        for line in frame.lines {
            if !line.matched { continue }
            if line.event.detail=="destruction" { destroys+=1 } else { resets+=1 }
        }
        height:=f32(51 if resets+destroys>0 else 35)
        gfx.fill_rect({r.x,y,r.width,height},{22,30,42,250})
        gfx.fill_rect({r.x,y,3,height},tint)
        label:="Worker" if frame.worker else "Allocator"
        draw_text(fit_text(fmt.tprintf("%s · %s",label,frame.ambient.label),r.width-11,12),r.x+7,y+2,12,tint)
        draw_text(fit_text(fmt.tprintf("Temp · %s",frame.temp.label),r.width-11,12),r.x+7,y+18,12,ink)
        if resets+destroys>0 {
            detail:=fmt.tprintf("Resets %d · Destructions %d",resets,destroys)
            draw_text(fit_text(detail,r.width-11,12),r.x+7,y+34,12,gfx.Color{243,186,111,255})
        }
    }
}

allocator_source :: proc(a:^Editor,site:e.Cleanup_Site,label:string) {
    if site.source.file=="" { return }
    ctx:=&a.ui
    row(ctx,23)
    if button(ctx,fmt.tprintf("%s · %s",memory_endpoint_location(site),label)) {
        a.tabs.request={kind=.Definition,definition={source=site.source,file=a.catalog.entries[site.entry].file,name=site.label}}
    }
}

allocator_line_title :: proc(line:e.Allocator_Line)->string {
    ev:=line.event
    switch ev.kind {
    case .Override: return fmt.tprintf("Override %s",ev.site.label)
    case .Restore: return fmt.tprintf("Restore %s",ev.site.label)
    case .Argument: return fmt.tprintf("Argument · %s",ev.detail)
    case .Default: return fmt.tprintf("Default argument · %s",ev.detail)
    case .Explicit: return fmt.tprintf("Explicit %s takes precedence",ev.detail)
    case .Allocate: return fmt.tprintf("Uses %s",ev.detail)
    case .Growth: return fmt.tprintf("Growth of %s · stored allocator",ev.site.label)
    case .Reset: return fmt.tprintf("Matching %s",ev.detail) if line.matched else fmt.tprintf("Other %s",ev.detail)
    }
    return ""
}

allocator_context_inspector :: proc(a:^Editor) {
    ctx:=&a.ui
    row(ctx); ui.heading(ctx,"Allocator context")
    if !allocator_overlay_ready(a) { row(ctx); ui.text(ctx,"Waiting for memory analysis…"); return }
    frames,_:=allocator_selected_path(a)
    if len(frames)==1 && a.call_query.mode!=.Between {
        row(ctx,40); ui.text(ctx,"Select a call arrow to follow its incoming context.")
    }
    row(ctx,42); ui.text(ctx,"Cards show context on entry. Events include the surrounding scope and its cleanup.")
    for frame,i in frames {
        ui_id(ctx,i+1)
        defer ui.pop_id(ctx)
        if frame.hop.entry<0 || i>0 && frame.hop.call==0 {
            row(ctx,40); ui.text(ctx,"Unresolved target or multiple visits. No unique context traced."); break
        }
        prefix:="Worker thread" if frame.worker else "Caller" if i==0 else "Callee"
        row(ctx); ui.heading(ctx,fmt.tprintf("%s · %s",prefix,a.catalog.entries[frame.hop.entry].name))
        if i>0 { allocator_source(a,a.cleanup_review.index.call_sites[frame.hop.call],"Launch" if frame.worker else "Call") }
        for origin,j in ([2]e.Allocator_Origin{frame.ambient,frame.temp}) {
            ui_id(ctx,100+j)
            label:="context.allocator" if j==0 else "context.temp_allocator"
            row(ctx,36); ui.text(ctx,fmt.tprintf("%s → %s",label,origin.label))
            allocator_source(a,origin.site,"Origin")
            ui.pop_id(ctx)
        }
        for line,j in frame.lines {
            ui_id(ctx,1000+j); defer ui.pop_id(ctx)
            site:=line.event.site
            qualifier:="Conditional · " if site.guard!=e.GUARD_TRUE else ""
            row(ctx,38); ui.text(ctx,fmt.tprintf("%s%s → %s",qualifier,allocator_line_title(line),line.origin.label))
            allocator_source(a,site,memory_first_line(site.text))
            allocator_source(a,line.backing,"Backing allocation")
        }
    }
}
