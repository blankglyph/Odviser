package main

import "core:fmt"
import "core:slice"
import e "../engine"
import ui "../ui"

// One allocation site, its analyzed instances and their outcomes as a grid:
// a row per caller that decides the outcome, a column per allocator, and in
// each cell one chip per instance. A chip opens that outcome's lifecycle.
OUTCOME_TABLE_CHIP :: 22
OUTCOME_TABLE_ROW_LIMIT :: 12

Memory_Outcome_Ref :: struct { allocation,outcome:int }
Memory_Outcome_Table :: struct {
    site:e.Cleanup_Site,
    instances,outcomes:int,
    callers,allocators:[dynamic]int,                 // call ids (0: decided at the site) and allocator indices (-1: unresolved)
    cells:map[[2]int][dynamic]Memory_Outcome_Ref,    // {caller row, allocator column}
    focus:Memory_Outcome_Ref,                        // the current outcome, or {-1,-1}
}

// The allocation behind the current selection, or -1.
memory_outcome_table_allocation :: proc(v:^Cleanup_Review_View) -> int {
    if v.path_choice.valid {
        if e.memory_outcome_selection(v.path_choice.selection) { return v.path_choice.selection.index }
        path:=memory_selected_path(v,v.path_choice)
        if path.allocation>=0 && path.allocation<len(v.overview.allocations) { return path.allocation }
    }
    if v.subject.kind==.Allocation && v.subject.index>=0 && v.subject.index<len(v.overview.allocations) { return v.subject.index }
    return -1
}
// The outcome the current path follows: its selection, or the caller and
// allocator a warning's path established.
memory_outcome_table_focus :: proc(v:^Cleanup_Review_View) -> Memory_Outcome_Ref {
    if !v.path_choice.valid { return {-1,-1} }
    sel:=v.path_choice.selection
    if e.memory_outcome_selection(sel) { return {sel.index,sel.outcome} }
    path:=memory_selected_path(v,v.path_choice)
    if path.allocation<0 || path.allocation>=len(v.overview.allocations) { return {-1,-1} }
    for x,oi in v.overview.allocations[path.allocation].outcomes {
        if x.call==path.call && x.allocator==path.allocator { return {path.allocation,oi} }
    }
    return {-1,-1}
}
memory_fate_severity :: proc(fate:e.Memory_Fate) -> int {
    for f,i in MAP_FATE_ORDER { if f==fate { return i } }
    return 0
}
memory_outcome_table_build :: proc(a:^Editor,allocation:int,focus:=Memory_Outcome_Ref{-1,-1},allocator:=context.temp_allocator) -> Memory_Outcome_Table {
    v:=&a.cleanup_review
    t:=Memory_Outcome_Table{site=v.index.allocations[allocation].site,focus=focus}
    refs:=make([dynamic]Memory_Outcome_Ref,context.temp_allocator)
    worst:=make(map[int]int,context.temp_allocator); per_allocator:=make(map[int]int,context.temp_allocator)
    for item,ai in v.index.allocations {
        if item.site.entry!=t.site.entry || item.site.source!=t.site.source { continue }
        t.instances+=1
        for x,oi in v.overview.allocations[ai].outcomes {
            append(&refs,Memory_Outcome_Ref{ai,oi})
            worst[x.call]=max(worst[x.call],memory_fate_severity(x.fate)); per_allocator[x.allocator]+=1
        }
    }
    t.outcomes=len(refs)
    focus_call,focus_allocator:=-1,-2
    if focus.allocation>=0 { x:=v.overview.allocations[focus.allocation].outcomes[focus.outcome]; focus_call,focus_allocator=x.call,x.allocator }
    t.callers=make([dynamic]int,allocator); t.allocators=make([dynamic]int,allocator)
    for c in worst { append(&t.callers,c) }
    for x in per_allocator { append(&t.allocators,x) }
    // The current outcome's row and column first; then the outcome at the
    // site itself, the callers whose memory fares worst, and the busiest allocators.
    Order :: struct { a:^Editor, worst,per_allocator:^map[int]int, focus_call,focus_allocator:int }
    order:=Order{a,&worst,&per_allocator,focus_call,focus_allocator}
    context.user_ptr=&order
    slice.sort_by(t.callers[:],proc(x,y:int)->bool {
        o:=(^Order)(context.user_ptr)
        if (x==o.focus_call)!=(y==o.focus_call) { return x==o.focus_call }
        if (x==0)!=(y==0) { return x==0 }
        if o.worst[x]!=o.worst[y] { return o.worst[x]>o.worst[y] }
        return memory_outcome_caller(o.a,x)<memory_outcome_caller(o.a,y)
    })
    slice.sort_by(t.allocators[:],proc(x,y:int)->bool {
        o:=(^Order)(context.user_ptr)
        if (x==o.focus_allocator)!=(y==o.focus_allocator) { return x==o.focus_allocator }
        if o.per_allocator[x]!=o.per_allocator[y] { return o.per_allocator[x]>o.per_allocator[y] }
        return x<y
    })
    row_of:=make(map[int]int,context.temp_allocator); column_of:=make(map[int]int,context.temp_allocator)
    for c,i in t.callers { row_of[c]=i }
    for x,j in t.allocators { column_of[x]=j }
    t.cells=make(map[[2]int][dynamic]Memory_Outcome_Ref,allocator)
    for ref in refs {
        x:=v.overview.allocations[ref.allocation].outcomes[ref.outcome]
        key:=[2]int{row_of[x.call],column_of[x.allocator]}
        if key not_in t.cells { t.cells[key]=make([dynamic]Memory_Outcome_Ref,allocator) }
        cell:=&t.cells[key]; append(cell,ref)
    }
    return t
}
// "procedure:line" for a caller, or "At the site" for outcomes decided there.
memory_outcome_caller :: proc(a:^Editor,call:int) -> string {
    if call==0 { return "At the site" }
    site:=a.cleanup_review.index.call_sites[call]
    return fmt.tprintf("%s:%d",a.catalog.entries[site.entry].name,site.source.line)
}
memory_fate_short :: proc(fate:e.Memory_Fate) -> string {
    switch fate {
    case .Released: return "Released"
    case .Temp,.Arena: return memory_fate_title(fate)
    case .Possibly_Released: return "Maybe released"
    case .Stored: return "Stored"
    case .Handed_Off: return "Handed off"
    case .Transferred: return "Transferred"
    case .Mixed: return "Mixed"
    case .Unresolved: return "Unresolved"
    case .Unreleased: return "No release"
    }
    return ""
}
memory_outcome_select :: proc(v:^Cleanup_Review_View,ref:Memory_Outcome_Ref) {
    v.path_choice={true,{.Outcome,ref.allocation,ref.outcome}}; v.path_step= -1
    v.site=v.index.allocations[ref.allocation].site; v.has_site=true; v.site_reset= -1
    v.subject={.Allocation,ref.allocation}
}

memory_outcome_table :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review
    allocation:=memory_outcome_table_allocation(v)
    if allocation<0 { return }
    t:=memory_outcome_table_build(a,allocation,memory_outcome_table_focus(v))
    if t.outcomes==0 { return }
    row(ctx,26); ui.heading(ctx,"Outcomes at this site")
    row(ctx,58)
    ui.text(ctx,fmt.tprintf("%s · %s from %s and %s. Each instance is one analyzed execution of this site; each outcome is what happens to it for one caller and allocator. Click one to see its lifecycle.",
        memory_count(t.instances,"instance","instances"),memory_count(t.outcomes,"outcome","outcomes"),
        memory_count(len(t.callers),"caller","callers"),memory_count(len(t.allocators),"allocator","allocators")))

    width:=ui.get_layout(ctx).body.w
    label_w:=clamp(width*36/100,110,220)
    column_w:=max(i32(86),(width-label_w)/i32(max(1,len(t.allocators))))
    total_w:=label_w+column_w*i32(len(t.allocators))
    ui.layout_row(ctx,[]i32{total_w},24); header:=ui.layout_next(ctx)
    ui.draw_rect(ctx,header,ctx.style.colors[.TITLE_BG])
    ui.draw_control_text(ctx,"Caller  ·  allocator",{header.x,header.y,label_w,header.h},.SECONDARY_TEXT)
    for allocator,j in t.allocators {
        name:="unresolved" if allocator<0 else memory_map_allocator_title(a,allocator)
        cell:=ui.Rect{header.x+label_w+i32(j)*column_w,header.y,column_w,header.h}
        ui.draw_rect(ctx,{cell.x,cell.y,1,cell.h},MEMORY_GRID_BORDER)
        ui.draw_control_text(ctx,fit_text(name,f32(column_w-12),14),cell,.TITLE_TEXT)
    }
    limit:=len(t.callers) if v.outcome_table_all else min(len(t.callers),OUTCOME_TABLE_ROW_LIMIT)
    for caller,i in t.callers[:limit] {
        chips:=1
        for _,j in t.allocators { if cell,ok:=t.cells[{i,j}]; ok { chips=max(chips,len(cell)) } }
        ui.layout_row(ctx,[]i32{total_w},i32(chips)*OUTCOME_TABLE_CHIP+6); r:=ui.layout_next(ctx)
        if ui.intersection(ui.clip(ctx),r).h<=0 { continue }
        ui.draw_rect(ctx,{r.x,r.y+r.h-1,r.w,1},MEMORY_GRID_BORDER)
        ui.draw_control_text(ctx,fit_text(memory_outcome_caller(a,caller),f32(label_w-12),14),{r.x,r.y+3,label_w,OUTCOME_TABLE_CHIP-3},.TEXT)
        for _,j in t.allocators {
            x:=r.x+label_w+i32(j)*column_w
            ui.draw_rect(ctx,{x,r.y,1,r.h},MEMORY_GRID_BORDER)
            cell,ok:=t.cells[{i,j}]
            if !ok { continue }
            for ref,k in cell {
                outcome:=v.overview.allocations[ref.allocation].outcomes[ref.outcome]
                chip:=ui.Rect{x+4,r.y+3+i32(k)*OUTCOME_TABLE_CHIP,column_w-8,OUTCOME_TABLE_CHIP-3}
                ui_id(ctx,ref.allocation+1); ui_id(ctx,ref.outcome+1); id:=ui.get_id(ctx,"outcome chip"); ui.pop_id(ctx); ui.pop_id(ctx)
                if ui.button_pressed(ctx,id,chip) { memory_outcome_select(v,ref); t.focus=ref }
                current:=ref==t.focus
                ui.draw_surface(ctx,chip,ctx.style.colors[.ACCENT] if current || ctx.focus_id==id else ctx.style.colors[.BORDER])
                ui.draw_surface(ctx,{chip.x+1,chip.y+1,chip.w-2,chip.h-2},ctx.style.colors[.SELECTION_BG] if current else ctx.style.colors[.BUTTON_HOVER] if ui.hot(ctx,chip) else ctx.style.colors[.BUTTON],2)
                ui.draw_rect(ctx,{chip.x+1,chip.y+2,4,chip.h-4},memory_map_fate_tint(outcome.fate))
                text:=memory_fate_short(outcome.fate)
                if outcome.lifetime.state!=.None { text=e.memory_lifetime_label(outcome.lifetime.state) }
                if memory_partial_outcome(v,ref.allocation,ref.outcome) { text=fmt.tprintf("Incomplete · %s",text) }
                if visit:=e.memory_iteration_title(&v.index,v.index.allocations[ref.allocation].site); visit!="" && len(cell)>1 { text=fmt.tprintf("%s · %s",text,visit) }
                ui.draw_control_text(ctx,fit_text(text,f32(chip.w-14),14),{chip.x+4,chip.y,chip.w-6,chip.h},.TEXT)
            }
        }
    }
    if len(t.callers)>OUTCOME_TABLE_ROW_LIMIT {
        row(ctx)
        label:=fmt.tprintf("Show all %d callers",len(t.callers)) if !v.outcome_table_all else "Show fewer callers"
        if button(ctx,label) { v.outcome_table_all=!v.outcome_table_all }
    }
}
