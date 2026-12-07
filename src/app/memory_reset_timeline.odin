package main

import "core:fmt"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import e "../engine"
import ui "../ui"

// The reset timeline reads one arena reset as time: what was allocated
// before it (spans ending at the cut), what still points into the arena when
// it runs or is kept in a field (lines crossing the cut), and what is read or
// handed to unknown code afterwards (marks past the cut). Within the reset's
// procedure the order is the statement order; sites in other procedures keep
// the order of the search that found them.
RESET_ROW_HEIGHT :: 40
RESET_HEADING_HEIGHT :: 26
RESET_AXIS_HEIGHT :: 38

reset_timeline_before :: proc(kind:e.Cleanup_Kind) -> bool {
    #partial switch kind {
    case .Later_Read,.Caller_Read,.Unknown_Call,.Caller_Unknown_Call: return false
    }
    return true
}
reset_timeline_operation :: proc(reset:e.Cleanup_Reset) -> string {
    if reset.scoped { return "Temp region ends" }
    if strings.contains(reset.site.text,"_destroy(") { return "Arena destroyed" }
    return "Arena reset"
}
// What a row's line means, for the reader and for tests.
reset_timeline_note :: proc(kind:e.Cleanup_Kind) -> string {
    switch kind {
    case .Allocation: return "freed by this reset"
    case .Prior_Allocation: return "allocated by an earlier call, freed by this reset"
    case .At_Reset,.Caller_Binding: return "binding can retain an address into retired storage"
    case .External_Store,.Prior_Store: return "field can retain a stale address after the reset"
    case .Later_Read,.Caller_Read: return "may read released memory"
    case .Unknown_Call,.Caller_Unknown_Call: return "handed to code with unknown effects"
    }
    return ""
}

// The last earlier reset of the same arena in the same procedure, or -1:
// the start of the lifetime this reset ends.
reset_timeline_previous :: proc(idx:^e.Cleanup_Index,reset:e.Cleanup_Reset) -> int {
    storage:=e.allocator_storage(idx,reset.arena); best:= -1
    for r,i in idx.resets {
        if r.site.entry!=reset.site.entry || r.site.order>=reset.site.order || r.arena==0 || e.allocator_storage(idx,r.arena)!=storage { continue }
        if best<0 || r.site.order>idx.resets[best].site.order { best=i }
    }
    return best
}
cleanup_section_filter :: proc(a:^Editor) {
    v:=&a.cleanup_review
    section:=memory_filter_choice(a,v.overview_section,.Reset_Results,int(v.section))
    set_cleanup_section(v,Cleanup_Section(section))
}

set_cleanup_section :: proc(v:^Cleanup_Review_View,section:Cleanup_Section) {
    if v.section==section { return }
    v.section=section; v.finding= -1; v.reset_scroll=true
}

cleanup_reset_timeline :: proc(a:^Editor,reset:e.Cleanup_Reset) {
    ctx:=&a.ui; v:=&a.cleanup_review
    // Rank the sites on each side of the cut in execution order.
    before:=make([dynamic]int,context.temp_allocator); after:=make([dynamic]int,context.temp_allocator)
    for finding,i in v.result.items {
        if v.section!=.All && v.section!=cleanup_section(finding.kind) { continue }
        if reset_timeline_before(finding.kind) { append(&before,i) } else { append(&after,i) }
    }
    order :: proc(list:[]int,items:[]e.Cleanup_Finding) {
        context.user_ptr=raw_data(items)
        slice.sort_by(list,proc(x,y:int)->bool {
            items:=([^]e.Cleanup_Finding)(context.user_ptr)
            a,b:=items[x].site,items[y].site
            if a.entry!=b.entry { return a.entry<b.entry }
            if a.order!=b.order { return a.order<b.order }
            return x<y
        })
    }
    order(before[:],v.result.items[:]); order(after[:],v.result.items[:])
    // Sites in the reset's own procedure first, in statement order.
    stable_local :: proc(list:^[dynamic]int,items:[]e.Cleanup_Finding,entry:int) {
        local:=make([dynamic]int,context.temp_allocator); other:=make([dynamic]int,context.temp_allocator)
        for i in list { if items[i].site.entry==entry { append(&local,i) } else { append(&other,i) } }
        clear(list); append(list,..local[:]); append(list,..other[:])
    }
    stable_local(&before,v.result.items[:],reset.site.entry); stable_local(&after,v.result.items[:],reset.site.entry)
    rank:=make(map[int]f32,context.temp_allocator)
    for i,k in before { rank[i]=(f32(k)+0.5)/f32(len(before)) }
    for i,k in after { rank[i]=(f32(k)+0.5)/f32(len(after)) }

    if v.reset_scroll { ui.get_container(ctx,"Sites").scroll={}; v.reset_scroll=false }
    row(ctx,-1); ui.begin_panel(ctx,"Sites"); defer ui.end_panel(ctx)
    if len(before)+len(after)==0 { row(ctx); ui.text(ctx,"No matching sites in this group."); return }
    width:=ui.get_layout(ctx).body.w
    label_w:=clamp(width*32/100,200,420)
    row(ctx,RESET_AXIS_HEIGHT); axis:=ui.layout_next(ctx)
    plot_x0:=axis.x+label_w+12; plot_x1:=axis.x+axis.w-12
    cut:=plot_x0+(plot_x1-plot_x0)*58/100
    x_of :: proc(i:int,before:bool,rank:map[int]f32,x0,cut,x1:i32) -> i32 {
        r:=rank[i]
        if before { return x0+14+i32(f32(cut-x0-28)*r) }
        return cut+14+i32(f32(x1-cut-28)*r)
    }

    // The axis: where the region begins, the cut, and what follows.
    procedure:=&a.catalog.entries[reset.site.entry]
    start:="Earlier reset or allocator creation"
    if reset.scoped && reset.since>0 { start=fmt.tprintf("Temp region begins in %s",procedure.name) }
    else if previous:=reset_timeline_previous(&v.index,reset); previous>=0 {
        start=fmt.tprintf("Previous reset  ·  %s:%d",procedure.name,v.index.resets[previous].site.source.line)
    }
    ui.draw_rect(ctx,{plot_x0,axis.y+axis.h-1,plot_x1-plot_x0,1},MEMORY_GRID_BORDER)
    ui.draw_control_text(ctx,fit_text(start,f32(cut-plot_x0-20),14),{plot_x0,axis.y,cut-plot_x0-8,18},.SECONDARY_TEXT)
    ui.draw_control_text(ctx,"Before the reset",{plot_x0,axis.y+18,cut-plot_x0-8,18},.TITLE_TEXT)
    ui.draw_control_text(ctx,"After the reset",{cut+8,axis.y+18,plot_x1-cut-8,18},.TITLE_TEXT)
    cut_title:=fmt.tprintf("%s  ·  %s:%d",reset_timeline_operation(reset),procedure.name,reset.site.source.line)
    ui.draw_control_text(ctx,fit_text(cut_title,f32(plot_x1-cut-16),14),{cut+8,axis.y,plot_x1-cut-8,18},.SECONDARY_TEXT)
    top:=axis.y

    // One row per site and kind: loop visits of the same statement share it.
    Row_Key :: struct { kind:e.Cleanup_Kind, entry:int, source:e.Source_Location, label:string }
    visits:=make(map[Row_Key]int,context.temp_allocator)
    for finding in v.result.items { visits[{finding.kind,finding.site.entry,finding.site.source,finding.site.label}]+=1 }
    drawn:=make(map[Row_Key]bool,context.temp_allocator)
    previous:=e.Cleanup_Kind.Allocation
    first:=true
    // What crosses the cut comes first: references and stores that outlive
    // the reset, then uses after it, then the allocations it frees.
    groups:=[?]e.Cleanup_Kind{.At_Reset,.Caller_Binding,.External_Store,.Prior_Store,.Later_Read,.Caller_Read,.Unknown_Call,.Caller_Unknown_Call,.Allocation,.Prior_Allocation}
    #assert(len(groups)==len(e.Cleanup_Kind))
    for kind in groups {
        for finding,i in v.result.items {
            if finding.kind!=kind || v.section!=.All && v.section!=cleanup_section(kind) { continue }
            key:=Row_Key{kind,finding.site.entry,finding.site.source,finding.site.label}
            if drawn[key] { continue }
            drawn[key]=true
            starts_group:=first || kind!=previous
            if starts_group {
                row(ctx,RESET_HEADING_HEIGHT); h:=ui.layout_next(ctx)
                if !first { ui.draw_rect(ctx,{h.x,h.y-1,plot_x1-h.x,1},ctx.style.colors[.BORDER]) }
                ui.draw_control_text(ctx,cleanup_kind_title(kind),{h.x,h.y+4,label_w,h.h-4},.TITLE_TEXT)
                ui.draw_control_text(ctx,fit_text(reset_timeline_note(kind),f32(plot_x1-plot_x0),14),{plot_x0,h.y+4,plot_x1-plot_x0,h.h-4},.SECONDARY_TEXT)
                previous=kind; first=false
            }
            row(ctx,RESET_ROW_HEIGHT); r:=ui.layout_next(ctx)
            // Guide the eye between labels and leave the plotted spans clear.
            if !starts_group { ui.draw_rect(ctx,{r.x,r.y-1,min(label_w,r.w),1},MEMORY_GRID_BORDER) }
            if ui.intersection(ui.clip(ctx),r).h<=0 { continue }
            ui_id(ctx,i+1); id:=ui.get_id(ctx,"reset row"); ui.pop_id(ctx)
            if ui.button_pressed(ctx,id,r) { v.finding=i }
            ui.list_row_background(ctx,r,i==v.finding,ctx.focus_id==id)
            site:=finding.site
            title:=site.label
            if site.deferred { title=fmt.tprintf("%s   (deferred)",title) }
            place:=memory_site_place(a,site)
            if count:=visits[key]; count>1 {
                item:=&a.catalog.entries[site.entry]
                place=fmt.tprintf("%s.%s   ·   %s:%d   ·   %d loop visits",item.package_name,item.name,filepath.base(site.source.file),site.source.line,count)
            }
            if site.entry!=reset.site.entry || site.guard!=e.GUARD_TRUE || reset.site.guard!=e.GUARD_TRUE { place=fmt.tprintf("%s   ·   possible",place) }
            ui.draw_control_text(ctx,fit_text(title,f32(label_w-12),16),{r.x,r.y,label_w,20},.TEXT)
            ui.draw_control_text(ctx,fit_text(place,f32(label_w-12),14),{r.x,r.y+20,label_w,20},.SECONDARY_TEXT)

            y:=r.y+r.h/2
            x:=x_of(i,reset_timeline_before(kind),rank,plot_x0,cut,plot_x1)
            dashed :: proc(ctx:^ui.Context,x0,x1,y:i32,color:ui.Color) {
                for x:=x0;x<x1;x+=12 { ui.draw_rect(ctx,{x,y-1,min(7,x1-x),3},color) }
            }
            switch kind {
            case .Allocation:
                ui.draw_rect(ctx,{x,y-3,cut-x,6},MEMORY_LIVE)
                memory_mark(ctx,.Start,x,y); memory_mark(ctx,.End,cut,y)
            case .Prior_Allocation:
                dashed(ctx,plot_x0,x,y,MEMORY_LIVE)
                ui.draw_rect(ctx,{x,y-3,cut-x,6},MEMORY_LIVE)
                memory_mark(ctx,.Existing,x,y); memory_mark(ctx,.End,cut,y)
            case .At_Reset,.Caller_Binding:
                ui.draw_rect(ctx,{x,y-1,cut-x,3},MEMORY_EXISTING)
                dashed(ctx,cut,plot_x1-8,y,MEMORY_UNCERTAIN)
                memory_mark(ctx,.Reference,x,y); memory_mark(ctx,.OpenEnd,plot_x1-6,y,MEMORY_UNCERTAIN)
            case .External_Store,.Prior_Store:
                ui.draw_rect(ctx,{x,y-2,cut-x,4},MEMORY_EXISTING)
                dashed(ctx,cut,plot_x1-8,y,MEMORY_END)
                ui.draw_surface(ctx,{x-5,y-5,10,10},MEMORY_EXISTING,5)
                memory_mark(ctx,.OpenEnd,plot_x1-6,y,MEMORY_END)
            case .Later_Read,.Caller_Read:
                dashed(ctx,cut,x,y,MEMORY_UNCERTAIN)
                memory_mark(ctx,.Warning,x,y)
            case .Unknown_Call,.Caller_Unknown_Call:
                dashed(ctx,cut,x,y,MEMORY_UNCERTAIN)
                memory_mark(ctx,.PossibleWarning,x,y)
            }
        }
    }
    // The cut runs through every row.
    bottom:=ui.get_layout(ctx).body.y+ui.get_layout(ctx).next_row
    ui.draw_rect(ctx,{cut-1,top,3,max(0,bottom-top)},MEMORY_END)
}
