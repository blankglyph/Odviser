package main

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import e "../engine"
import ui "../ui"

// The lifecycle diagram lays one evidence path out as a swimlane graph:
// one lane per procedure, one node per step in execution order, and a final
// node that states why the path ends.
LIFECYCLE_NODE_WIDTH :: 188
LIFECYCLE_NODE_HEIGHT :: 42
LIFECYCLE_GAP :: 32
LIFECYCLE_LANE_HEIGHT :: 54
LIFECYCLE_LABEL_WIDTH :: 176
LIFECYCLE_END_WIDTH :: 210
LIFECYCLE_HEADER_HEIGHT :: 24
LIFECYCLE_EDGE :: ui.Color{118,140,150,255}
LIFECYCLE_SIDE_MIN_WIDTH :: 1000 // details panel width that fits the list beside the diagram

Memory_Lifecycle :: struct {
    lanes:[]int,   // catalog entry of each lane, in order of first appearance
    lane_of:[]int, // lane of each step
    hidden:int,    // leading call-chain steps folded into the first node, or 0
}
Memory_Lifecycle_Reveal :: struct { choice:Memory_Path_Choice, step:int, hidden:int }

// A path often starts with the calls that carry a value down from main. Fold
// that chain into one node, keeping its last call and the step at keep visible.
memory_lifecycle_chain :: proc(path:e.Memory_Evidence,keep:int) -> int {
    run:=0
    for s in path.steps { if s.kind!=.Argument { break }; run+=1 }
    hidden:=run-1
    if keep>=0 { hidden=min(hidden,keep) }
    return hidden if hidden>=2 else 0
}
// The fold is chosen once per path, from the step selected when the path is
// first shown, so later clicks never move the nodes under the pointer.
Memory_Lifecycle_Fold :: struct { choice:Memory_Path_Choice, hidden:int }
memory_lifecycle_layout :: proc(path:e.Memory_Evidence,hidden:=0,allocator:=context.temp_allocator) -> Memory_Lifecycle {
    lanes:=make([dynamic]int,allocator); lane_of:=make([]int,len(path.steps),allocator)
    hidden:=clamp(hidden,0,max(0,len(path.steps)-1))
    for s,i in path.steps {
        if i<hidden { continue }
        lane:= -1
        for entry,j in lanes { if entry==s.site.entry { lane=j; break } }
        if lane<0 { lane=len(lanes); append(&lanes,s.site.entry) }
        lane_of[i]=lane
    }
    for i in 0..<hidden { lane_of[i]=lane_of[hidden] }
    return {lanes[:],lane_of,hidden}
}
// Folded steps share column 0; position len(steps) is the end node.
memory_lifecycle_column :: proc(layout:Memory_Lifecycle,step:int) -> int {
    if layout.hidden==0 { return step }
    return max(0,step-layout.hidden+1)
}

memory_lifecycle_tint :: proc(ctx:^ui.Context,kind:e.Memory_Evidence_Kind) -> ui.Color {
    #partial switch kind {
    case .Allocator,.Allocation,.Local_Storage,.Static_Storage: return MEMORY_LIVE
    case .Release,.Reset,.Scope_End,.Container_Remove: return MEMORY_END
    case .Drop,.Opaque_Call,.Ownership_Transfer,.Warning,.Release_Attempt,.Invalid_Wait,.Backing_Move: return MEMORY_UNCERTAIN
    case .Use,.Allocator_Lifetime: return MEMORY_EXISTING
    }
    return ctx.style.colors[.SECONDARY_TEXT]
}
memory_stop_title :: proc(stop:e.Memory_Evidence_Stop) -> string {
    switch stop {
    case .Complete: return "Observation reached"
    case .No_Release_Observed: return "No release traced"
    case .Allocator_Managed: return "No matching reset"
    case .Opaque_Call: return "Opaque call"
    case .External_Result: return "Leaves the project"
    case .Shared_Storage: return "Shared storage"
    case .Async_Order: return "Asynchronous order unknown"
    case .Unknown_Origin: return "Unknown origin"
    case .Unknown_Continuation: return "Trace ends here"
    case .Search_Limit: return "Search limit reached"
    case .Invalid_Selection: return "Unavailable"
    }
    return ""
}
memory_step_conditional :: proc(path:e.Memory_Evidence,step:e.Memory_Evidence_Step) -> bool {
    if step.kind==.Reset && path.lifetime.reset>0 { return path.lifetime.state==.Conditional }
    return step.site.guard!=e.GUARD_TRUE
}
memory_step_tint :: proc(ctx:^ui.Context,path:e.Memory_Evidence,step:e.Memory_Evidence_Step) -> ui.Color {
    if step.kind==.Reset && path.lifetime.state==.Conditional { return MEMORY_UNCERTAIN }
    return memory_lifecycle_tint(ctx,step.kind)
}
memory_stop_tint :: proc(stop:e.Memory_Evidence_Stop) -> ui.Color {
    #partial switch stop {
    case .Complete: return MEMORY_LIVE
    case .No_Release_Observed: return MEMORY_END
    case .Allocator_Managed: return MEMORY_EXISTING
    }
    return MEMORY_UNCERTAIN
}
memory_trace_reason :: proc(path:e.Memory_Evidence)->string {
    if path.stop_reason!="" { return path.stop_reason }
    return memory_path_end(path.stop)
}

memory_endpoint_location :: proc(site:e.Cleanup_Site)->string {
    loc:=site.source
    if loc.file=="" { return "" }
    return fmt.tprintf("%s:%d:%d",filepath.base(loc.file),loc.line,loc.column)
}

// A witness supports only the shown path, including when its endpoint is
// conclusive. A collapsed comparison has not even queried its peer yet.
memory_branch_note :: proc(path:e.Memory_Evidence)->string {
    if path.branch.site.source.file!="" {
        return fmt.tprintf("Shown branch only · %s = %s. Other paths need separate evidence.",memory_first_line(path.branch.site.text),"true" if path.branch.taken else "false")
    }
    return "This trace covers one path only. Other paths need separate evidence."
}

memory_endpoint_title :: proc(path:e.Memory_Evidence) -> string {
    if path.lifetime.state!=.None { return e.memory_lifetime_label(path.lifetime.state) }
    if path.stop!=.Complete { return memory_stop_title(path.stop) }
    if len(path.steps)==0 { return "No endpoint recorded" }
    last:=path.steps[len(path.steps)-1]
    switch last.kind {
    case .Release:
        if .Object_Identity in path.release_reasons { return "Release target uncertain" }
        if .Conditional in path.release_reasons { return "Release on this branch" }
        if path.fate==.Possibly_Released { return "Release site reached" }
        return "Individual release traced"
    case .Release_Attempt: return "Individual free attempted"
    case .Field_Store,.Container_Store: return "Store traced"
    case .Ownership_Transfer: return "Ownership transferred"
    case .Drop: return "Reference dropped"
    case .Reset: return "Allocator reset traced"
    case .Scope_End: return "Scope ended"
    case .Use: return "Use traced"
    case .Completion: return "Worker completion traced"
    case .Completion_Check: return "Completion checked"
    case .Warning: return "Warning site reached"
    case .Return: return "Value returned"
    case .Condition: return "Condition reached"
    case .Backing_Move: return "Backing move traced"
    case .Container_Remove: return "Container entry removed"
    case .Allocator,.Allocation,.Assignment,.Static_Storage,.Local_Storage,.Backing_Borrow,.Element,.Argument,.Result,.Call_Write,
         .Callback,.Thread,.Payload_Copy,.Invalid_Wait,.Cancellation,.Loop_Back,.Opaque_Call,.Allocator_Lifetime:
        return memory_step_name(last.kind)
    }
    return ""
}
memory_endpoint_tint :: proc(path:e.Memory_Evidence) -> ui.Color {
    if path.lifetime.state==.Conditional || path.possible { return MEMORY_UNCERTAIN }
    return memory_stop_tint(path.stop)
}
memory_first_line :: proc(text:string) -> string {
    line:=text
    if i:=strings.index_byte(line,'\n'); i>=0 { line=line[:i] }
    return strings.trim_space(line)
}
memory_procedure_title :: proc(a:^Editor,entry:int) -> string {
    item:=&a.catalog.entries[entry]
    return fmt.tprintf("%s.%s",item.package_name,item.name)
}

// The step the overview currently points at, or -1.
memory_lifecycle_cursor :: proc(v:^Cleanup_Review_View,path:e.Memory_Evidence) -> int {
    // Some rows keep a step index of their own list; ignore one this path lacks.
    if v.path_step>=0 { return v.path_step if v.path_step<len(path.steps) else -1 }
    if v.has_site { return memory_path_start(path,v.site) }
    return -1
}
memory_lifecycle_select :: proc(a:^Editor,path:e.Memory_Evidence,step:int,open:bool) {
    v:=&a.cleanup_review
    v.path_step=step; v.site=path.steps[step].site; v.has_site=true; v.site_reset= -1
    if open { a.tabs.request={kind=.MemorySite,path=memory_graph_bookmark(v)} }
}
memory_lifecycle_node_x :: proc(column:int) -> i32 {
    return LIFECYCLE_LABEL_WIDTH+LIFECYCLE_GAP/2+i32(column)*(LIFECYCLE_NODE_WIDTH+LIFECYCLE_GAP)
}
lifecycle_lane_y :: proc(canvas:ui.Rect,lane:int) -> i32 { return canvas.y+i32(lane)*LIFECYCLE_LANE_HEIGHT }
// The final position, one past the last step, holds the end node in the last step's lane.
lifecycle_node_rect :: proc(canvas:ui.Rect,layout:Memory_Lifecycle,step:int,width:i32=LIFECYCLE_NODE_WIDTH) -> ui.Rect {
    lane:=layout.lane_of[min(step,len(layout.lane_of)-1)]
    x:=memory_lifecycle_node_x(memory_lifecycle_column(layout,step))
    return {canvas.x+x,lifecycle_lane_y(canvas,lane)+(LIFECYCLE_LANE_HEIGHT-LIFECYCLE_NODE_HEIGHT)/2,width,LIFECYCLE_NODE_HEIGHT}
}
memory_lifecycle_edge :: proc(ctx:^ui.Context,from,to:ui.Vec2,color:ui.Color) {
    mid:=from.x+(to.x-from.x)/2
    ui.draw_rect(ctx,{from.x,from.y-1,max(0,mid-from.x),2},color)
    ui.draw_rect(ctx,{mid-1,min(from.y,to.y)-1,2,abs(to.y-from.y)+2},color)
    ui.draw_rect(ctx,{mid,to.y-1,max(0,to.x-mid-5),2},color)
    ui.draw_rect(ctx,{to.x-7,to.y-4,2,8},color)
    ui.draw_rect(ctx,{to.x-5,to.y-3,2,6},color)
    ui.draw_rect(ctx,{to.x-3,to.y-1,2,2},color)
}

// The evidence path the Memory details panel should draw, if any.
memory_lifecycle_path :: proc(a:^Editor) -> (e.Memory_Evidence,bool) {
    v:=&a.cleanup_review
    if v.tracking.panel || v.item<0 && v.page!=.Map || !v.path_choice.valid { return {},false }
    path:=memory_selected_path(v,v.path_choice)
    return path,len(path.steps)>0
}
// Draws the lifecycle diagram and returns the vertical space it used, so a
// list below it can keep the clicked row in place. A zero panel height fills
// the remaining space of the current panel instead.
memory_lifecycle_band :: proc(a:^Editor,path:e.Memory_Evidence,panel_height:i32=0) -> i32 {
    ctx:=&a.ui; v:=&a.cleanup_review
    cursor:=memory_lifecycle_cursor(v,path)
    if v.lifecycle_fold.choice!=v.path_choice { v.lifecycle_fold={v.path_choice,memory_lifecycle_chain(path,cursor)} }
    chain:=v.lifecycle_fold.hidden
    unfolded:=v.lifecycle_unfolded==v.path_choice || cursor>=0 && cursor<chain
    layout:=memory_lifecycle_layout(path,0 if unfolded else chain)
    lanes:=i32(len(layout.lanes)); last:=len(path.steps)
    padding:=ctx.style.padding
    content:=ui.Vec2{memory_lifecycle_node_x(memory_lifecycle_column(layout,last))+LIFECYCLE_END_WIDTH+LIFECYCLE_GAP/2,lanes*LIFECYCLE_LANE_HEIGHT}
    full:=LIFECYCLE_HEADER_HEIGHT+ctx.style.spacing+content.y+2*padding+ctx.style.scrollbar_size
    height:=min(full,max(150,panel_height*55/100))

    // Header: what this path is and how it ends.
    ui.layout_row(ctx,[]i32{100,-160,150} if chain>0 else []i32{100,-1},LIFECYCLE_HEADER_HEIGHT); ui.heading(ctx,"Lifecycle")
    procedures:=0
    for s,i in path.steps {
        seen:=false
        for earlier in path.steps[:i] { if earlier.site.entry==s.site.entry { seen=true; break } }
        if !seen { procedures+=1 }
    }
    summary:=fmt.tprintf("%s · %s across %s",memory_endpoint_title(path),memory_count(last,"step","steps"),memory_count(procedures,"procedure","procedures"))
    if path.lifetime.state!=.None { summary=memory_lifetime_detail(a,path.lifetime) }
    summary=fmt.tprintf("%s · %s",memory_assessment(v,path),summary)
    destination:="its source file" if a.memory_investigation_view==.Source else "Visual Code"
    summary=fmt.tprintf("%s  ·  Click a step to inspect it. Double-click to open %s.",summary,destination)
    caption:=ui.layout_next(ctx)
    ui.draw_control_text(ctx,fit_text(summary,f32(caption.w-12),14),caption,.SECONDARY_TEXT)
    if chain>0 && button(ctx,"Fold call chain" if layout.hidden==0 else "Show call chain") {
        v.lifecycle_unfolded=v.path_choice if layout.hidden>0 else {}
    }
    prior_y:=ui.get_layout(ctx).next_row
    row(ctx,38); ui.text(ctx,memory_branch_note(path))
    if reason:=memory_trace_reason(path); reason!="" {
        site:=path.steps[last-1].site
        row(ctx,26)
        if button(ctx,fmt.tprintf("Last supported step · %s",memory_endpoint_location(site))) {
            request_memory_site(a,site,.Source,false)
        }
        row(ctx,38); ui.text(ctx,reason)
    }
    if why:=memory_release_detail(a,path); why!="" { row(ctx,20); ui.text(ctx,why) }
    if visit:=memory_summary_visit(&v.index,path); visit!="" { row(ctx,20); ui.text(ctx,visit) }
    memory_lifecycle_comparison(a,path)
    extra:=ui.get_layout(ctx).next_row-prior_y

    cnt:=ui.get_container(ctx,"Memory lifecycle")
    reveal:=Memory_Lifecycle_Reveal{v.path_choice,cursor,layout.hidden}
    if reveal!=v.lifecycle_reveal {
        v.lifecycle_reveal=reveal
        if cursor>=0 && cnt.body.w>0 {
            left:=memory_lifecycle_node_x(memory_lifecycle_column(layout,cursor))+padding
            low:=left+LIFECYCLE_NODE_WIDTH+padding-cnt.body.w; high:=left-LIFECYCLE_LABEL_WIDTH-padding
            cnt.scroll.x=max(0,high if low>high else clamp(cnt.scroll.x,low,high))
            top:=i32(layout.lane_of[cursor])*LIFECYCLE_LANE_HEIGHT+padding
            low=top+LIFECYCLE_LANE_HEIGHT+padding-cnt.body.h; high=top-padding
            cnt.scroll.y=max(0,high if low>high else clamp(cnt.scroll.y,low,high))
        } else { cnt.scroll={} }
    }
    row(ctx,height-LIFECYCLE_HEADER_HEIGHT-ctx.style.spacing if panel_height>0 else -1); ui.begin_panel(ctx,"Memory lifecycle"); defer ui.end_panel(ctx)
    // A plain wheel scrolls along the path when the lanes already fit vertically.
    if ctx.scroll_target==cnt && ctx.wheel.x==0 && content.y+2*padding<=cnt.rect.h-ctx.style.scrollbar_size {
        ctx.wheel.x=ctx.wheel.y; ctx.wheel.y=0
    }
    ui.layout_row(ctx,[]i32{content.x},content.y); canvas:=ui.layout_next(ctx)
    body:=cnt.body
    for lane in 0..<len(layout.lanes) {
        fill:=MEMORY_LANE_BACKGROUND if lane%2==0 else ctx.style.colors[.PANEL_BG]
        y:=lifecycle_lane_y(canvas,lane)
        ui.draw_rect(ctx,{body.x,y,body.w,LIFECYCLE_LANE_HEIGHT},fill)
        ui.draw_rect(ctx,{body.x,y+LIFECYCLE_LANE_HEIGHT-1,body.w,1},MEMORY_GRID_BORDER)
    }

    // Nodes scroll under the pinned lane labels. A folded call chain is the
    // first node; the steps it covers are not drawn.
    ui.push_clip_rect(ctx,{body.x+LIFECYCLE_LABEL_WIDTH,body.y,max(0,body.w-LIFECYCLE_LABEL_WIDTH),body.h})
    first:=layout.hidden
    if first>0 {
        from:=lifecycle_node_rect(canvas,layout,0); to:=lifecycle_node_rect(canvas,layout,first)
        memory_lifecycle_edge(ctx,{from.x+from.w,from.y+from.h/2},{to.x,to.y+to.h/2},LIFECYCLE_EDGE)
    }
    for i in first..<last {
        from:=lifecycle_node_rect(canvas,layout,i); to:=lifecycle_node_rect(canvas,layout,i+1,LIFECYCLE_END_WIDTH)
        color:=memory_endpoint_tint(path) if i+1==last else LIFECYCLE_EDGE
        memory_lifecycle_edge(ctx,{from.x+from.w,from.y+from.h/2},{to.x,to.y+to.h/2},color)
    }
    if first>0 {
        r:=lifecycle_node_rect(canvas,layout,0)
        id:=ui.get_id(ctx,"lifecycle chain")
        if ui.button_pressed(ctx,id,r) { v.lifecycle_unfolded=v.path_choice }
        ui.draw_surface(ctx,r,ctx.style.colors[.ACCENT if ctx.focus_id==id else .BORDER])
        ui.draw_surface(ctx,{r.x+1,r.y+1,r.w-2,r.h-2},ctx.style.colors[.BUTTON_HOVER if ui.hot(ctx,r) else .PANEL_BG],2)
        origin:=&a.catalog.entries[path.steps[0].site.entry]
        ui.draw_control_text(ctx,fit_text(fmt.tprintf("Called from %s",origin.name),f32(r.w-16),16),{r.x+4,r.y+2,r.w-8,18},.TITLE_TEXT)
        ui.draw_control_text(ctx,fit_text(fmt.tprintf("Steps 1-%d  ·  click to show",first),f32(r.w-16),14),{r.x+4,r.y+21,r.w-8,18},.SECONDARY_TEXT)
    }
    for i in first..<last {
        s:=path.steps[i]
        r:=lifecycle_node_rect(canvas,layout,i)
        if ui.intersection(r,ui.clip(ctx)).w<=0 { continue }
        ui_id(ctx,i+1); id:=ui.get_id(ctx,"lifecycle step"); ui.pop_id(ctx)
        if ui.button_pressed(ctx,id,r) { memory_lifecycle_select(a,path,i,ctx.left_clicks>=2); cursor=i }
        selected:=i==cursor
        fill:=ctx.style.colors[.SELECTION_BG] if selected else ctx.style.colors[.BUTTON_HOVER] if ui.hot(ctx,r) else ctx.style.colors[.BUTTON]
        ui.draw_surface(ctx,r,ctx.style.colors[.ACCENT if selected || ctx.focus_id==id else .BORDER])
        ui.draw_surface(ctx,{r.x+1,r.y+1,r.w-2,r.h-2},fill,2)
        ui.draw_rect(ctx,{r.x+1,r.y+3,4,r.h-6},memory_step_tint(ctx,path,s))
        text_w:=f32(r.w-16)
        title:=fmt.tprintf("%d  %s",i+1,memory_step_name(s.kind))
        if memory_step_conditional(path,s) {
            ui.draw_control_text(ctx,"if",{r.x+r.w-24,r.y+2,22,18},.SECONDARY_TEXT)
            text_w-=20
        }
        ui.draw_control_text(ctx,fit_text(title,text_w,16),{r.x+4,r.y+2,r.w-8,18},.TITLE_TEXT)
        detail:=fmt.tprintf("line %d  ·  %s",s.site.source.line,memory_first_line(s.site.text))
        ui.draw_control_text(ctx,fit_text(detail,f32(r.w-16),14),{r.x+4,r.y+21,r.w-8,18},.SECONDARY_TEXT)
    }
    end:=lifecycle_node_rect(canvas,layout,last,LIFECYCLE_END_WIDTH)
    if ui.button_pressed(ctx,ui.get_id(ctx,"Lifecycle endpoint"),end) {
        memory_lifecycle_select(a,path,last-1,ctx.left_clicks>=2)
    }
    tint:=memory_endpoint_tint(path)
    ui.draw_surface(ctx,end,tint)
    ui.draw_surface(ctx,{end.x+2,end.y+2,end.w-4,end.h-4},ctx.style.colors[.PANEL_BG],2)
    ui.draw_control_text(ctx,fit_text(memory_endpoint_title(path),f32(end.w-16),16),{end.x+4,end.y+2,end.w-8,18},.TITLE_TEXT)
    outcome:=memory_fate_title(path.fate) if path.fate!=.Unresolved else ""
    if path.possible && path.fate!=.Possibly_Released { outcome=fmt.tprintf("%s · possible",outcome) if outcome!="" else "Possible outcome" }
    if path.stop!=.Complete || path.stop_reason!="" { outcome=memory_endpoint_location(path.steps[last-1].site) }
    ui.draw_control_text(ctx,fit_text(outcome,f32(end.w-16),14),{end.x+4,end.y+21,end.w-8,18},.SECONDARY_TEXT)
    ui.pop_clip_rect(ctx)

    // Pinned lane labels name the procedure each lane belongs to.
    for entry,lane in layout.lanes {
        y:=lifecycle_lane_y(canvas,lane)
        label:=ui.Rect{body.x,y,LIFECYCLE_LABEL_WIDTH,LIFECYCLE_LANE_HEIGHT-1}
        ui.draw_rect(ctx,label,ctx.style.colors[.WINDOW_BG])
        ui.draw_rect(ctx,{label.x+label.w-1,label.y,1,label.h},MEMORY_GRID_BORDER)
        count:=0
        for l in layout.lane_of[first:] { if l==lane { count+=1 } }
        item:=&a.catalog.entries[entry]
        ui.draw_control_text(ctx,fit_text(item.name,f32(label.w-14),16),{label.x,y+6,label.w-4,18},.TITLE_TEXT)
        ui.draw_control_text(ctx,fit_text(fmt.tprintf("%s  ·  %s",item.package_name,memory_count(count,"step","steps")),f32(label.w-14),14),{label.x,y+25,label.w-4,18},.SECONDARY_TEXT)
    }
    return height+extra+ctx.style.spacing
}

// Compact list of the whole path for the investigation tab's Inspector.
memory_path_step_list :: proc(a:^Editor,link:Memory_Graph_Path,path:e.Memory_Evidence) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if len(path.steps)==0 { return }
    open:=!v.path_steps_closed
    row(ctx); ui.disclosure(ctx,"Lifecycle",&open)
    v.path_steps_closed=!open
    if !open { return }
    previous:= -1
    for s,i in path.steps {
        if s.site.entry!=previous {
            row(ctx,20); ui.caption(ctx,memory_procedure_title(a,s.site.entry)); previous=s.site.entry
        }
        row(ctx,22); r:=ui.layout_next(ctx)
        ui_id(ctx,i+1); id:=ui.get_id(ctx,"path step"); ui.pop_id(ctx)
        pressed:=ui.button_pressed(ctx,id,r)
        current:=i==link.step
        ui.list_row_background(ctx,r,current,ctx.focus_id==id)
        ui.draw_surface(ctx,{r.x+8,r.y+7,8,8},memory_step_tint(ctx,path,s),2)
        label:=fmt.tprintf("%d  %s  ·  line %d",i+1,memory_step_name(s.kind),s.site.source.line)
        ui.draw_control_text(ctx,fit_text(label,f32(r.w-30),14),{r.x+18,r.y,r.w-18,r.h},.TEXT if current else .SECONDARY_TEXT)
        if pressed && !current { next:=link; next.step=i; request_memory_path_step(a,next) }
    }
    row(ctx,22); r:=ui.layout_next(ctx)
    ui.draw_surface(ctx,{r.x+8,r.y+7,8,8},memory_endpoint_tint(path),2)
    ui.draw_control_text(ctx,fmt.tprintf("Ends  ·  %s",memory_endpoint_title(path)),{r.x+18,r.y,r.w-18,r.h},.SECONDARY_TEXT)
}
