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
    cnt.focus_group=ui.get_container(ctx,"State Explorer")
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
        else if p.view==.Calls { ui.label(ctx,"No resolved call paths found for this field in this search.") }
        else if p.view==.Diagnostics { ui.label(ctx,"No project diagnostics in this scope.") }
        else {
            f:=p.filters
            if !f.writes && !f.reads && !f.initializers && !f.addresses { ui.label(ctx,"Select an access type to show sites.") }
            else if f.writes && !f.reads && !f.initializers && !f.addresses && p.result.empty_message!="" { ui.label(ctx,p.result.empty_message) }
            else { ui.label(ctx,"No sites match these filters.") }
        }
        return
    }
    id:=ui.get_id(ctx,"Occurrences")
    // A click or arrow key can give the list focus during this frame.
    defer ui.register_focus(ctx,id,cnt.body)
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

STATE_SITE_FILTERS :: [5]string{"Writes","Reads","Initializers","Address taken","Include locals"}

// Measure the label and its hit area together. Keep the scope checkbox apart
// from the access types, dropping the divider when it starts a new line.
state_filter_layout :: proc(ctx:^ui.Context,width:i32,field:bool) -> (cells:[len(STATE_SITE_FILTERS)]ui.Rect,height:i32) {
    h :: 24
    x,y:=i32(0),i32(0)
    for label,i in STATE_SITE_FILTERS {
        locals:=i==len(cells)-1
        if locals && !field { break }
        w:=min(width,h+2*ctx.style.padding+ctx.text_width(ctx.style.font,label))
        if locals { x+=4*ctx.style.spacing }
        if x>0 && x+w>width { x=0; y+=h+ctx.style.spacing }
        cells[i]={x,y,w,h}
        x+=w+ctx.style.spacing
    }
    return cells,y+h
}

state_site_filters :: proc(ctx:^ui.Context,p:^State_Page,cells:[]ui.Rect,height:i32) {
    row(ctx,height)
    area:=ui.layout_next(ctx)
    f:=&p.filters
    values:=[len(STATE_SITE_FILTERS)]^bool{&f.writes,&f.reads,&f.initializers,&f.addresses,&f.local}
    changed:=false
    for label,i in STATE_SITE_FILTERS {
        cell:=cells[i]
        if cell.w<=0 { continue }
        r:=ui.Rect{area.x+cell.x,area.y+cell.y,cell.w,cell.h}
        if i==len(values)-1 && cell.x>0 {
            ui.draw_rect(ctx,{r.x-2*ctx.style.spacing,r.y+4,1,r.h-8},ctx.style.colors[.BORDER])
        }
        ui.layout_set_next(ctx,r,false)
        if .CHANGE in ui.checkbox(ctx,label,values[i]) { changed=true }
    }
    if changed { state_filter_rows(p) }
}

state_header :: proc(a:^Editor,p:^State_Page,area:gfx.Rectangle) -> (height:f32) {
    ctx:=&a.ui
    pad,gap:=ctx.style.padding,ctx.style.spacing
    width:=max(1,i32(area.width)-2*pad)
    if p.contracts || p.inputs.parameter!=nil {
        tabs:=state_input_tabs(&p.inputs)
        height=f32(2*pad+28+20+2*22+3*gap)
        if p.contracts { height+=f32(24+gap) }
        else if tabs.count>1 { height+=f32(i32(bordered_tab_rows(ctx,tabs.labels[:tabs.count],width))*(28+gap)) }
        if panel(ctx,"State Explorer",{area.x,area.y,area.width,height}) {
            defer ui.end_window(ctx)
            if p.contracts { state_contract_header(a,p) } else { state_input_header(a,p,&tabs) }
        }
        return
    }
    q:=&p.result
    field:=q.target.field!=""
    d:=q.target.owner
    name:=fmt.tprintf("%s.%s",d.package_name,d.name)
    if field { name=fmt.tprintf("%s.%s",name,q.target.field) }
    title:=fmt.tprintf("%s  ·  %s",name,q.scope_label)
    scope:=state_scope_text(q.scope)
    missing:=a.state_explorer.build.missing_collections
    partial:=q.project_incomplete || len(q.scope.excluded)>0 || missing!=""

    labels:=[]string{"Direct sites","Through calls","Diagnostics"}
    active:=int(p.view)
    if !field {
        labels={"Direct sites","Diagnostics"}
        if p.view==.Diagnostics { active=1 }
    }
    scope_width:=ctx.text_width(ctx.style.font,scope)+2*pad
    inline_scope:=ctx.text_width(ctx.style.font,title)+2*pad+scope_width+82+2*gap<=width
    cells,filters_height:=state_filter_layout(ctx,width,field)
    // Reserve the same space across views so the list and preview stay put.
    tabs:=i32(bordered_tab_rows(ctx,labels,width))
    header:=2*pad+28+gap+tabs*(28+gap)+filters_height+gap+22
    if !inline_scope { header+=20+gap }
    if partial { header+=22+gap }
    height=f32(header)
    if !panel(ctx,"State Explorer",{area.x,area.y,area.width,height}) { return }
    defer ui.end_window(ctx)
    if inline_scope { ui.layout_row(ctx,{-83-scope_width-2*gap,scope_width,82},28) }
    else { ui.layout_row(ctx,{-83-gap,82},28) }
    state_line(ctx,title,ui.layout_next(ctx),.ACCENT)
    if inline_scope { ui.caption(ctx,scope) }
    if button(ctx,"Refresh") { refresh_index(a); return }
    if !inline_scope { row(ctx,20); state_line(ctx,scope,ui.layout_next(ctx),.SECONDARY_TEXT) }
    if partial {
        coverage:="Partial"
        if missing!="" {
            label:="Missing collections" if strings.contains(missing,", ") else "Missing collection"
            coverage=fmt.tprintf("%s · %s: %s",coverage,label,missing)
        }
        if n:=len(q.possible_destinations); n>0 { coverage=fmt.tprintf("%s · %s",coverage,state_count(n,"possible destination")) }
        if n:=len(q.project_gaps); n>0 { coverage=fmt.tprintf("%s · %s",coverage,state_count(n,"project gap")) }
        if n:=len(q.scope.excluded); n>0 { coverage=fmt.tprintf("%s · %d excluded",coverage,n) }
        row(ctx,22); state_line(ctx,coverage,ui.layout_next(ctx),.SECONDARY_TEXT)
    }

    if choice:=bordered_tab_strip(ctx,"State views",labels,active,28); choice>=0 && choice!=active {
        state_select_view(p,State_Result_View(choice) if field || choice==0 else .Diagnostics)
    }
    switch p.view {
    case .Direct:
        state_site_filters(ctx,p,cells[:],filters_height)
        shown:=fmt.tprintf("%d of %s · %s",p.visible_sites,state_count(len(q.occurrences),"site"),state_count(p.visible_procedures,"procedure"))
        totals:=fmt.tprintf("%s · %s total",state_count(q.writers,"writer"),state_count(q.readers,"reader"))
        totals_width:=ctx.text_width(ctx.style.font,totals)+2*pad
        if ctx.text_width(ctx.style.font,shown)+2*pad+gap+totals_width>width {
            shown=fmt.tprintf("%d of %s",p.visible_sites,state_count(len(q.occurrences),"site"))
        }
        if ctx.text_width(ctx.style.font,shown)+2*pad+gap+totals_width<=width {
            ui.layout_row(ctx,{-1-totals_width-gap,totals_width},22)
            ui.label(ctx,shown)
            ui.caption(ctx,totals)
        } else {
            row(ctx,22); state_line(ctx,shown,ui.layout_next(ctx),.TEXT)
        }
    case .Calls:
        found:=&p.inputs.callers
        row(ctx,24)
        state_line(ctx,fmt.tprintf("%s · %s from %s",state_count(q.writers,"direct writer"),
            state_count(len(found.examples),"example"),state_count(found.inputs,"input")),ui.layout_next(ctx),.TEXT)
        row(ctx,22)
        note:="Resolved paths only · Select an example to follow its calls to the write."
        if found.limited { note="Partial · Search limit reached. More paths may exist." }
        state_line(ctx,note,ui.layout_next(ctx),.SECONDARY_TEXT)
    case .Diagnostics:
        row(ctx,24)
        state_line(ctx,fmt.tprintf("%s · %s across the project",state_count(q.unresolved_destinations,"unresolved selector destination"),
            state_count(q.unbound_stores,"unbound indirect store")),ui.layout_next(ctx),.TEXT)
        row(ctx,22)
        state_line(ctx,"Possible destinations match by name only. They do not count as confirmed writes.",ui.layout_next(ctx),.SECONDARY_TEXT)
    }
    return
}

state_explorer_ui :: proc(a:^Editor,p:^State_Page,w,h:f32) {
    x:=a.graph_workspace.x
    y:=f32(44+EDITOR_TAB_BAR_HEIGHT)
    area:=gfx.Rectangle{x,y,max(1,w-x),max(1,h-y-24)}
    if p.paused || p.error!="" || p.result.status!=.Ready { state_loading(a,p,area); return }
    header:=state_header(a,p,area)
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

state_scope_text :: proc(settings:e.State_Scope) -> string {
    target:=settings.target
    if target=="" { target=fmt.tprintf("%v_%v",ODIN_OS,ODIN_ARCH) }
    scope:=fmt.tprintf("%s · active only · tests %s · dependencies %s",target,
        "on" if settings.include_tests else "off","on" if settings.include_dependencies else "off")
    if len(settings.defines)>0 { scope=fmt.tprintf("%s · %s",scope,strings.join(settings.defines,", ",context.temp_allocator)) }
    return scope
}

state_scope_line :: proc(ctx:^ui.Context,settings:e.State_Scope) {
    row(ctx,20); state_line(ctx,state_scope_text(settings),ui.layout_next(ctx),.SECONDARY_TEXT)
}
