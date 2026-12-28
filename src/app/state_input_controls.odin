package main

import "base:runtime"
import "core:fmt"
import ast "core:odin/ast"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

STATE_INPUT_ACTION :: "Analyze parameter"

// A cheap signature check can offer the action on a cached catalog. A badge
// is always sourced from the completed analysis, never from this hint.
state_input_candidate :: proc(c:^e.Catalog,d:^e.Catalog_Entry,name:string) -> bool {
    // Each alias uses its own file's imports. Bound the walk like state_type
    // so malformed cycles cannot stall Inspector or force syntax attachment.
    scope,typ:=d,name
    for _ in 0..<64 {
        typ=strings.trim_space(typ)
        if typ=="" { return false }
        // Match the helper and parenthesized types unwrapped by state_type.
        if strings.has_prefix(typ,"#type") { typ=typ[len("#type"):]; continue }
        if typ[0]=='(' && typ[len(typ)-1]==')' { typ=typ[1:len(typ)-1]; continue }
        if typ[0]=='^' { return true }
        if typ[0]=='[' { return strings.has_prefix(strings.trim_space(typ[1:]),"]") }
        if strings.contains_any(typ,":{(") { return false }
        pkg:=scope.package_path
        local,sep,member:=strings.partition(typ,".")
        if sep!="" { pkg=c.navigation.body_imports[{scope.file,strings.trim_space(local)}]; typ=strings.trim_space(member) }
        scope=c.navigation.names[{pkg,typ}]
        if scope==nil { return false }
        if scope.kind==.Type { typ=scope.members }
        else if scope.kind==.Constant {
            // The catalog classifies "Ptr :: (^Row)" as a constant.
            _,_,value:=strings.partition(scope.signature,"::")
            typ=strings.trim_space(value)
            if !strings.has_prefix(typ,"(") { return false }
        } else { return false }
    }
    return false
}

state_source_input :: proc(a:^Editor,file:string,offset:int) -> e.State_Parameter_Key {
    c:=a.catalog
    if c==nil || c.syntax_stale || c.cancelled { return {} }
    at:=offset
    if a.source_links.ready && a.source_links.catalog==c {
        def:=a.source_links.targets[offset]
        if def.kind=="Parameter" && def.source.file==file { at=def.source.offset }
    }
    source:=c.navigation.files[file]
    if source==nil || !e.ensure_file_syntax(c,source) { return {} }
    for d in c.navigation.file_entries[source] {
        if d.kind!=.Procedure || d.value==nil || at<d.source.offset || at>=d.source.end_offset { continue }
        lit,ok:=d.value.derived.(^ast.Proc_Lit)
        if !ok || lit.type.params==nil { continue }
        i:=0
        for field in lit.type.params.list {
            if len(field.names)==0 { i+=1 }
            for name in field.names {
                if name.pos.offset==at && i<len(d.params) && state_input_candidate(c,d,d.params[i].type_name) {
                    return {d,i}
                }
                i+=1
            }
        }
    }
    return {}
}

// The same procedure backs the root card, its Inputs node and the Inspector.
// Do not scan the catalog, touch worker data or issue queries on idle frames.
state_graph_procedure :: proc(a:^Editor,n:^e.Node) -> ^e.Catalog_Entry {
    if a.catalog==nil || !a.viewing || a.view_mode!=.VisualCode { return nil }
    key:=a.body_entry_key
    if procedure_root_view(a) { key=a.visual_code_root_key }
    else if n.kind!=.Entry || n.scope!=a.view.root_scope { return nil }
    d:=a.catalog.navigation.active[key]
    if d==nil || d.kind!=.Procedure || d.source.file!=n.source.file || d.source.offset!=n.source.offset { return nil }
    return d
}

state_input_badges :: proc(a:^Editor,d:^e.Catalog_Entry) -> []^e.State_Parameter {
    b:=a.state_explorer.build
    if d==nil || b==nil || b.worker!=nil || sync.atomic_load(&b.stop) || !state_build_current(a,b) ||
       b.catalog.syntax_pending || !b.index.ready || b.index.cancelled { return nil }
    if b.badge_entry!=d {
        context.allocator=runtime.heap_allocator()
        b.badge_entry=d
        resize(&b.badges,len(d.params))
        for &badge,i in b.badges {
            badge,_=e.state_parameter_query(&b.index,{d,i})
            a.state_explorer.badge_queries+=1
        }
    }
    return b.badges[:]
}

state_input_controls :: proc(a:^Editor,d:^e.Catalog_Entry) {
    if d==nil || d.kind!=.Procedure || a.catalog==nil || !d.active { return }
    ctx:=&a.ui
    badges:=state_input_badges(a,d)
    heading:=false
    for param,i in d.params {
        badge:=badges[i] if i<len(badges) else nil
        if badge==nil && !state_input_candidate(a.catalog,d,param.type_name) { continue }
        if !heading { row(ctx,24); ui.heading(ctx,"Parameter effects"); heading=true }
        label:=STATE_INPUT_ACTION
        if badge!=nil {
            label=state_effect_label(badge.effect)
            if check,_:=e.state_review_input(&a.state_explorer.build.review,badge); check!=nil {
                label=state_contract_label(check.status)
            }
        }
        else if a.catalog.syntax_stale || a.catalog.cancelled || len(badges)>0 { label="Unavailable" }
        else if b:=a.state_explorer.build; b!=nil && !sync.atomic_load(&b.stop) {
            label="Pending…" if b.worker!=nil else "Unavailable"
        }
        ui_id(ctx,i)
        row(ctx,30)
        rect:=ui.layout_next(ctx)
        id:=ui.get_id(ctx,"State input")
        pressed:=ui.button_pressed(ctx,id,rect)
        ui.draw_control_frame(ctx,id,rect,.BUTTON)
        width:=min(rect.w*2/3,ctx.text_width(ctx.style.font,label)+2*ctx.style.padding)
        state_line(ctx,param.name,{rect.x,rect.y,rect.w-width,rect.h},.TEXT)
        state_line(ctx,label,{rect.x+rect.w-width,rect.y,width,rect.h},.ACCENT)
        if ui.hot(ctx,rect) { a.state_explorer.input_tip=true }
        ui.pop_id(ctx)
        if pressed && label!="Unavailable" {
            request:=State_Request{parameter={d,i}}
            if a.view_mode==.Source { request.file=d.source.file }
            state_request(a,request)
        }
    }
}

State_Input_Tabs :: struct {
    labels:[4]string,
    effects:[4]e.State_Parameter_Effect,
    count,active:int,
}

state_input_tabs :: proc(v:^State_Input_View) -> (tabs:State_Input_Tabs) {
    param:=v.parameter
    if param==nil { return }
    tabs.labels[0]="Uses"
    tabs.effects[0]=param.effect
    tabs.count=1
    available:=[3]bool{param.direct!=0,param.indirect.use!=0 || v.traces[.Indirect].status==.Ready,param.proof[.Unknown].use!=0}
    labels:=[3]string{"Direct write","Through calls","Unknown"}
    for effect,i in ([3]e.State_Parameter_Effect{.Direct,.Indirect,.Unknown}) {
        if !available[i] { continue }
        if !v.uses && v.effect==effect { tabs.active=tabs.count }
        tabs.labels[tabs.count]=labels[i]
        tabs.effects[tabs.count]=effect
        tabs.count+=1
    }
    return
}

state_input_header :: proc(a:^Editor,p:^State_Page,tabs:^State_Input_Tabs) {
    ctx:=&a.ui
    v:=&p.inputs; param:=v.parameter
    d:=param.key.entry
    b:=a.state_explorer.build
    check,saved:=e.state_review_input(&b.review,param)
    editable:=saved || check==nil && d.project_source && !d.nested_literal && p.key.field!="_"
    if editable { ui.layout_row(ctx,{-263-2*ctx.style.spacing,180,82},28) }
    else { ui.layout_row(ctx,{-83-ctx.style.spacing,82},28) }
    label:=state_effect_label(param.effect)
    if !v.uses && v.effect==.Indirect { label=state_effect_label(.Indirect) }
    if check!=nil { label=fmt.tprintf("%s · %s",state_contract_label(check.status),label) }
    name:=fmt.tprintf("%s  ·  %s.%s(%s)",label,d.package_name,d.name,p.key.field)
    if param.returns_alias { name=fmt.tprintf("%s  ·  Returns alias",name) }
    state_line(ctx,name,ui.layout_next(ctx),.ACCENT)
    if editable {
        action:="Remove expectation" if saved else "Expect read-only"
        enabled:=b.review.problem=="" && !a.protected_project && !a.persistence.session_only
        if ui.action_button(ctx,action,enabled) {
            context.allocator=context.temp_allocator
            if item,ok:=e.state_expectation(b.catalog,param); ok { state_edit_expectation(a,item,!saved) }
            else { a.status="Select a named input declared in the project." }
            return
        }
    }
    if button(ctx,"Refresh") { refresh_index(a); return }
    state_scope_line(ctx,p.result.scope)
    if tabs.count>1 {
        choice:=bordered_tab_strip(ctx,"Parameter evidence",tabs.labels[:tabs.count],tabs.active,28)
        if choice>=0 && choice!=tabs.active { state_input_rows(a,p,tabs.effects[choice],choice==0) }
    }
    trace:=&v.traces[v.effect]
    row(ctx,22)
    desc:="No writes found through this input in the active scope."
    if v.uses {
        if param.effect==.Read_Only && param.returns_alias { desc="No writes found here. Callers can write through the returned reference." }
        else if param.effect!=.Read_Only { desc="Local uses and arguments in this procedure." }
        else if len(param.uses)==0 { desc="No uses found in the active scope." }
    } else if trace.more {
        desc=fmt.tprintf("Showing %d calls · Select the last row to continue",len(trace.hops))
    } else if len(trace.hops)>0 {
        last:=trace.hops[len(trace.hops)-1]
        path:=state_path_text(trace.path[:])
        if trace.path_limited { path=fmt.tprintf("%s… (partial path)",path) }
        action:="May write" if v.effect!=.Unknown else state_reason_label(last.use.reason)
        desc=fmt.tprintf("%s · %s%s · %s",action,p.key.field,path,state_count(len(trace.hops)-1,"call"))
    }
    state_line(ctx,desc,ui.layout_next(ctx),.TEXT)
    row(ctx,22)
    note:="Other references can still write to the same data."
    if param.effect==.Read_Only {
        note="Odin does not enforce this inference. Other references may write."
    } else if param.effect!=.Unknown && param.proof[.Unknown].use!=0 {
        if !v.uses && v.effect==.Unknown { note="Partial · This input also has a known write." }
        else { note="Partial · Select Unknown to inspect unresolved effects on this input." }
    } else if param.effect==.Unknown {
        note="A write through this input is still possible."
    }
    if check!=nil {
        if check.problem!="" { note=check.problem }
        if param.contract!=0 { note=fmt.tprintf("Read-only contract on line %d · %s",check.source.line,note) }
        if saved { note=fmt.tprintf("Expected read-only · Saved in project · %s",note) }
    }
    if b.review.problem!="" { note=b.review.problem }
    state_line(ctx,note,ui.layout_next(ctx),.SECONDARY_TEXT)
}
state_socket_label :: proc(name:string,effect:e.State_Parameter_Effect) -> string {
    tags:=[e.State_Parameter_Effect]string{.Direct="write",.Indirect="via call",.Unknown="?",.Read_Only="read-only"}
    return fmt.tprintf("%s · %s",name,tags[effect])
}

state_contract_label :: proc(status:e.State_Contract_Status) -> string {
    labels:=[e.State_Contract_Status]string{.Verified="Contract verified",.Violated="Contract violated",
        .Unverified="Contract unverified",.Invalid="Invalid contract"}
    return labels[status]
}

state_contract_header :: proc(a:^Editor,p:^State_Page) {
    ctx:=&a.ui
    view:=p.review
    n:=view.counts
    item:^e.State_Expectation
    if p.selected>=0 && p.selected<len(p.rows) { item=view.saved[p.rows[p.selected].index] }
    if item!=nil { ui.layout_row(ctx,{-226-2*ctx.style.spacing,142,82},28) }
    else { ui.layout_row(ctx,{-83-ctx.style.spacing,82},28) }
    state_line(ctx,"Read-only contracts",ui.layout_next(ctx),.ACCENT)
    if item!=nil && ui.action_button(ctx,"Remove saved",!a.protected_project && !a.persistence.session_only) {
        state_edit_expectation(a,item^,false)
        return
    }
    if button(ctx,"Refresh") { refresh_index(a); return }
    state_scope_line(ctx,p.result.scope)
    row(ctx,22)
    counts:=fmt.tprintf("%d verified · %d violated · %d unverified · %d invalid",
        n[.Verified],n[.Violated],n[.Unverified],n[.Invalid])
    if view.skipped>0 { counts=fmt.tprintf("%s · %d saved outside scope",counts,view.skipped) }
    state_line(ctx,counts,ui.layout_next(ctx),.TEXT)
    row(ctx,22)
    note:="Select a contract to inspect the evidence. Ctrl+Enter opens its source."
    if len(view.contracts)==0 { note="Choose Expect read-only on a parameter tab or add // odviser:readonly p above a procedure." }
    if item!=nil { note=fmt.tprintf("Saved · %s · %s.%s(%s) · input %d",item.file,item.package_name,item.procedure,item.parameter,item.input) }
    if p.result.project_incomplete { note="Partial · Source errors may have hidden declarations. Refresh after correcting them." }
    if view.problem!="" { note=fmt.tprintf("Partial · %s",view.problem) }
    state_line(ctx,note,ui.layout_next(ctx),.SECONDARY_TEXT)
    label :: "Needs review only"
    ui.layout_row(ctx,{24+2*ctx.style.padding+ctx.text_width(ctx.style.font,label)},24)
    if .CHANGE in ui.checkbox(ctx,label,&p.issues_only) { state_filter_rows(p) }
}
