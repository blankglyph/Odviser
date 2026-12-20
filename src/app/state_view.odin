package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

state_line :: proc(ctx:^ui.Context,text:string,r:ui.Rect,role:ui.Role) {
    if r.w<=0 { return }
    fit:=text
    if ctx.text_width(ctx.style.font,text)>r.w-2*ctx.style.padding {
        lo,hi:=0,len(text)
        for lo<hi {
            mid:=(lo+hi+1)/2
            if ctx.text_width(ctx.style.font,fmt.tprintf("%s…",utf8_prefix(text,mid)))<=r.w-2*ctx.style.padding { lo=mid }
            else { hi=mid-1 }
        }
        fit=fmt.tprintf("%s…",utf8_prefix(text,lo))
    }
    ui.draw_control_text(ctx,fit,r,role)
}

state_rows_ui :: proc(a:^Editor,p:^State_Page,area:gfx.Rectangle) {
    ctx:=&a.ui
    narrow:=area.width<840
    height:=i32(48) if narrow else i32(32)
    cnt:=ui.get_container(ctx,"State results")
    size:=ui.Vec2{0,i32(len(p.rows))*height}
    cnt.content_size=size
    if p.reveal {
        y:=i32(p.selected)*height
        cnt.scroll.y=clamp(cnt.scroll.y,max(0,y+height-i32(area.height)+2*ctx.style.padding),y)
        p.reveal=false
    }
    if !panel(ctx,"State results",area,true,.BASE) { return }
    defer { ui.end_window(ctx); cnt.content_size=size }
    if len(p.rows)==0 {
        row(ctx,30)
        if p.contracts {
            if p.review.problem!="" { ui.label(ctx,"Saved expectations could not be checked.") }
            else if len(p.review.contracts)==0 { ui.label(ctx,"No read-only contracts found in the active scope.") }
            else { ui.label(ctx,"No contracts need review in this scope.") }
        }
        else if p.inputs.through { ui.label(ctx,"No resolved call paths found for this field in this search.") }
        else if p.filters.gaps { ui.label(ctx,"No project diagnostics in this scope.") }
        else if p.result.empty_message!="" { ui.label(ctx,p.result.empty_message) }
        else { ui.label(ctx,"No sites match these filters.") }
        return
    }
    id:=ui.get_id(ctx,"Occurrences")
    ui.register_focus(ctx,id,cnt.body)
    if a.popup==.None && (ctx.focus_id==id || ctx.focus_id==0 && !a.source_find.focus) {
        old:=p.selected
        keys:=ctx.key_pressed_bits
        if .UP in keys { p.selected=max(0,p.selected-1) }
        if .DOWN in keys { p.selected=min(len(p.rows)-1,p.selected+1) }
        if .HOME in keys { p.selected=0 }
        if .END in keys { p.selected=len(p.rows)-1 }
        if old!=p.selected { p.reveal=true; ui.set_focus(ctx,id) }
        if .RETURN in keys || .SPACE in keys { state_activate_row(a,p,p.selected,.CTRL in ctx.key_down_bits) }
    }
    first:=max(0,int((cnt.scroll.y-ctx.style.padding)/height))
    last:=min(len(p.rows),first+int(cnt.body.h/height)+3)
    body:=ui.get_layout(ctx).body
    for i in first..<last {
        r:=p.rows[i]
        rect:=ui.Rect{body.x,body.y+i32(i)*height,body.w,height}
        if ui.pressed_over(ctx,rect) {
            ui.set_focus(ctx,id)
            state_activate_row(a,p,i,.CTRL in ctx.key_down_bits || gfx.mouse_press_modifiers(.LEFT).ctrl)
            if r.kind==.Group || r.kind==.More { break }
        }
        if r.kind==.Group { ui.draw_rect(ctx,rect,ctx.style.colors[.PANEL_BG]) }
        ui.list_row_background(ctx,rect,p.selected==i,ctx.focus_id==id && p.selected==i)
        label,detail:=state_row_text(p,r)
        role:=ui.Role.ACCENT if r.kind==.More || r.kind==.Caller else ui.Role.TEXT
        if r.kind==.Contract {
            checks:=p.review.contracts if p.contracts else p.inputs.index.contracts
            if checks[r.index].status!=.Verified { role=.ACCENT }
        }
        if r.kind==.Group {
            fold:=p.folded[state_group(p,r.index).entry]
            ui.draw_icon(ctx,.COLLAPSED if fold else .EXPANDED,{rect.x+3,rect.y+(height-16)/2,16,16},ctx.style.colors[.TEXT])
            role=.ACCENT
        }
        x:=rect.x+22
        width:=max(0,rect.w-22)
        if narrow {
            state_line(ctx,label,{x,rect.y,width,24},role)
            state_line(ctx,detail,{x,rect.y+22,width,23},.SECONDARY_TEXT)
        } else {
            left:=width*45/100
            state_line(ctx,label,{x,rect.y,left,height},role)
            state_line(ctx,detail,{x+left,rect.y,width-left,height},.SECONDARY_TEXT)
        }
    }
}

state_loading :: proc(a:^Editor,p:^State_Page,area:gfx.Rectangle) {
    ctx:=&a.ui
    if !panel(ctx,"State Explorer",area) { return }
    defer ui.end_window(ctx)
    row(ctx,32); ui.heading(ctx,"State Explorer")
    text:=p.error
    if text=="" {
        if p.paused { text="Run the saved search against the current build." }
        else if a.catalog==nil { text="Waiting for the source catalog…" }
        else if a.catalog.syntax_stale || a.catalog.cancelled { text="Source catalog is stale. Refresh to continue." }
        else if a.catalog.syntax_pending { text="Waiting for project syntax…" }
        else { text="Indexing state accesses in the background…" }
    }
    row(ctx,56); ui.text(ctx,text)
    if p.paused {
        action:=STATE_INPUT_ACTION if p.key.input>0 else STATE_ACTION
        if p.contracts { action="Check read-only contracts" }
        row(ctx,28); if button(ctx,action) { p.paused=false }
    } else if p.error!="" || a.catalog!=nil && (a.catalog.syntax_stale || a.catalog.cancelled) {
        row(ctx,28); if button(ctx,"Refresh source index") { refresh_index(a) }
    }
    if p.contracts { return }
    row(ctx,60); ui.text(ctx,"Choose a parameter in Visual Code, or right-click a field or global in Source and choose Find state writers.")
}

state_count :: proc(n:int,noun:string) -> string {
    return fmt.tprintf("%d %s%s",n,noun,"" if n==1 else "s")
}

state_header :: proc(a:^Editor,p:^State_Page,area:gfx.Rectangle,narrow:bool) {
    ctx:=&a.ui
    if !panel(ctx,"State Explorer",area) { return }
    defer ui.end_window(ctx)
    q:=&p.result
    if p.contracts { state_contract_header(a,p); return }
    if p.inputs.parameter!=nil { state_input_header(a,p); return }
    d:=q.target.owner
    name:=fmt.tprintf("%s.%s",d.package_name,d.name)
    if q.target.field!="" { name=fmt.tprintf("%s.%s",name,q.target.field) }
    if q.target.field!="" { ui.layout_row(ctx,{-216-2*ctx.style.spacing,133,82},28) } else { ui.layout_row(ctx,{-83-ctx.style.spacing,82},28) }
    state_line(ctx,fmt.tprintf("%s  ·  %s",name,q.scope_label),ui.layout_next(ctx),.ACCENT)
    if q.target.field!="" && ui.action_button(ctx,"Through calls",true,p.inputs.through) { state_through_calls(p) }
    if button(ctx,"Refresh") { refresh_index(a); return }
    state_scope_line(ctx,q.scope)
    row(ctx,22)
    counts:=fmt.tprintf("%s · %s · %s",state_count(q.writers,"writer"),state_count(q.readers,"reader"),state_count(len(q.occurrences),"occurrence"))
    if p.inputs.through {
        found:=&p.inputs.callers
        state_line(ctx,fmt.tprintf("%s · %s from %s",state_count(q.writers,"direct writer"),
            state_count(len(found.examples),"example"),state_count(found.inputs,"input")),ui.layout_next(ctx),.TEXT)
        row(ctx,22)
        note:="Resolved paths only · Select an example to follow its calls to the write."
        if found.limited { note="Partial · Search limit reached. More paths may exist." }
        state_line(ctx,note,ui.layout_next(ctx),.SECONDARY_TEXT)
        row(ctx,26); if button(ctx,"Back to direct sites") { state_through_calls(p) }
        return
    }
    if !p.filters.gaps {
        counts=fmt.tprintf("%s   /   Showing %s · %s",counts,state_count(p.visible_sites,"site"),state_count(p.visible_procedures,"procedure"))
    } else {
        counts=fmt.tprintf("%d unresolved selector destinations · %d unbound indirect stores across the project",q.unresolved_destinations,q.unbound_stores)
    }
    state_line(ctx,counts,ui.layout_next(ctx),.TEXT)
    coverage:="Direct sites only · Caller evidence is separate"
    if q.project_incomplete || len(q.scope.excluded)>0 {
        coverage=fmt.tprintf("Partial · %s · %s · %d excluded · Direct sites only",
            state_count(len(q.possible_destinations),"possible destination"),state_count(len(q.project_gaps),"project gap"),len(q.scope.excluded))
    }
    if missing:=a.state_explorer.build.missing_collections; missing!="" { coverage=fmt.tprintf("Missing collection: %s · %s",missing,coverage) }
    row(ctx,22); state_line(ctx,coverage,ui.layout_next(ctx),.SECONDARY_TEXT)
    f:=&p.filters
    labels:=[6]string{"Writes","Reads","Initializers","Addresses","Local roots","Diagnostics"}
    toggles:=[6]^bool{&f.writes,&f.reads,&f.initializers,&f.addresses,&f.local,&f.gaps}
    columns(ctx,3 if narrow else 6,26)
    for label,i in labels {
        if ui.action_button(ctx,label,true,toggles[i]^) {
            if i!=5 && f.gaps { f.gaps=false; toggles[i]^=true }
            else { toggles[i]^= !toggles[i]^ }
            state_filter_rows(p)
        }
    }
}

state_explorer_ui :: proc(a:^Editor,p:^State_Page,w,h:f32) {
    x:=a.graph_workspace.x
    y:=f32(44+EDITOR_TAB_BAR_HEIGHT)
    area:=gfx.Rectangle{x,y,max(1,w-x),max(1,h-y-24)}
    if p.paused || p.error!="" || p.result.status!=.Ready { state_loading(a,p,area); return }
    narrow:=area.width<690
    header:=f32(150) if !narrow else f32(180)
    state_header(a,p,{x,y,area.width,header},narrow)
    if p.result.status!=.Ready { return }
    preview:=f32(0)
    if a.source_view_content.available { preview=max(0,min(area.height*0.43,area.height-header-88)) }
    state_rows_ui(a,p,{x,y+header,area.width,max(1,area.height-header-preview)})
    if preview<70 { return }
    ctx:=&a.ui
    top:=y+area.height-preview
    if panel(ctx,"State source navigation",{x,top,area.width,38},background=.CHROME) {
        history:=&a.source_history
        current:=source_history_at_current(a)
        ui.layout_row(ctx,{62,82,-1},26)
        back:=ui.action_button(ctx,"Back",current && history.index>0)
        forward:=ui.action_button(ctx,"Forward",current && history.index+1<len(history.entries))
        state_line(ctx,fmt.tprintf("%s  ·  line %d",a.source_view_content.file,a.source_view_target_line),ui.layout_next(ctx),.TEXT)
        ui.end_window(ctx)
        if back { source_history_move(a,-1) }
        if forward { source_history_move(a,1) }
    }
    saved:=a.graph_workspace
    a.graph_workspace={x,top+38,area.width,preview-38}
    source_view_ui(a,a.popup==.None)
    a.graph_workspace=saved
}

state_scope_line :: proc(ctx:^ui.Context,settings:e.State_Scope) {
    target:=settings.target
    if target=="" { target=fmt.tprintf("%v_%v",ODIN_OS,ODIN_ARCH) }
    scope:=fmt.tprintf("%s · active only · tests %s · dependencies %s",target,
        "on" if settings.include_tests else "off","on" if settings.include_dependencies else "off")
    if len(settings.defines)>0 { scope=fmt.tprintf("%s · %s",scope,strings.join(settings.defines,", ",context.temp_allocator)) }
    row(ctx,20); state_line(ctx,scope,ui.layout_next(ctx),.SECONDARY_TEXT)
}
