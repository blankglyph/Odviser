package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"

// Rows and expanded traces belong to this tab. The shared index stays immutable.
STATE_INPUT_PAGE :: 32
State_Input_View :: struct {
    index:^e.State_Index,
    parameter:^e.State_Parameter,
    effect:e.State_Parameter_Effect,
    traces:[e.State_Parameter_Effect]e.State_Parameter_Explanation,
    uses:bool,
    through:bool,
    callers:e.State_Field_Examples,
}

state_effect_label :: proc(effect:e.State_Parameter_Effect) -> string {
    switch effect {
    case .Direct: return "Direct mutation"
    case .Indirect: return "Indirect mutation"
    case .Unknown: return "Unknown"
    case .Read_Only: return "Inferred read-only"
    }
    return ""
}

state_reason_label :: proc(reason:e.State_Parameter_Reason) -> string {
    switch reason {
    case .None: return ""
    case .Call: return "Unresolved or unmodeled call"
    case .Store: return "Reference stored outside tracked locals"
    case .Return: return "Reference escapes through a return"
    case .Range: return "Untracked range binding"
    case .Alias: return "Untracked alias"
    case .Unresolved: return "Unresolved selector"
    case .Unsupported: return "Unsupported operation"
    case .Incomplete: return "Incomplete syntax"
    case .Limit: return "Alias tracking limit reached"
    }
    return ""
}

open_state_input :: proc(a:^Editor,key:e.State_Parameter_Key,example:=e.State_Field_Example{}) {
    d:=key.entry
    if d==nil || !d.active || key.position<0 || key.position>=len(d.params) { return }
    // Persist the name as well as the position. An edit that reorders two
    // parameters must not silently switch a saved tab to another input.
    p:=new_state_page()
    {
        context.allocator=context.temp_allocator
        set_state_key(p,{e.projection_file_identity(a.root,d.source.file),d.name,d.params[key.position].name,key.position+1})
    }
    if len(example.hops)>0 {
        context.allocator=mem.dynamic_arena_allocator(&p.arena)
        idx:=example.index
        p.inputs={index=idx,parameter=example.hops[0].parameter}
        p.inputs.traces[.Indirect]=e.state_field_explain(idx,example)
        a.state_explorer.explanations+=1
        p.result={status=.Ready,scope=idx.scope}
        state_input_rows(a,p,.Indirect,false)
    }
    new_editor_tab(a)
    tab:=a.tabs.items[a.tabs.active]
    tab.map_kind=.State; tab.state_page=p
    a.definition_links_enabled=true
    a.status="State Explorer · Enter previews a step. Ctrl+Enter opens it in Source."
    service_state(a)
}

state_resolve_input :: proc(a:^Editor,p:^State_Page,b:^State_Build) {
    c:=b.catalog
    context.allocator=context.temp_allocator
    file:=e.resolve_path(c.root,p.key.file)
    at:=p.key.input-1
    owner:^e.Catalog_Entry
    for d in c.navigation.file_entries[c.navigation.files[file]] {
        if d.name!=p.key.owner || d.kind!=.Procedure || !d.active { continue }
        // Two when arms can declare the same name. Only the active arm
        // has a published parameter in this State generation.
        if d.conditional && (e.State_Parameter_Key{d,at}) not_in b.index.by_parameter { continue }
        if owner!=nil { p.error="Ambiguous procedure. Select a unique procedure input."; return }
        owner=d
    }
    if owner==nil || at<0 || at>=len(owner.params) || owner.params[at].name!=p.key.field {
        p.error="The procedure or its inputs changed. Select the parameter again."
        return
    }
    param,status:=e.state_parameter_query(&b.index,{owner,at})
    a.state_explorer.queries+=1
    if status!=.Ready {
        p.error="Parameter unavailable. Check the active target, test and dependency filters, and input type."
        return
    }
    p.inputs={index=&b.index,parameter=param}
    p.result={status=.Ready,scope=b.index.scope}
    state_input_rows(a,p,param.effect,param.effect==.Read_Only)
}

state_input_rows :: proc(a:^Editor,p:^State_Page,effect:e.State_Parameter_Effect,uses:bool,more:=false) {
    v:=&p.inputs
    param:=v.parameter
    context.allocator=mem.dynamic_arena_allocator(&p.arena)
    v.effect=effect; v.uses=uses
    trace:=&v.traces[effect]
    first:=0
    if more {
        first=len(trace.hops)
        if e.state_parameter_more(v.index,trace,STATE_INPUT_PAGE)!=.Ready { return }
        a.state_explorer.explanations+=1
        pop(&p.rows) // replace the continuation control
    } else {
        clear(&p.rows)
        p.selected=0
        if !uses && trace.status!=.Ready {
            trace^=e.state_parameter_explain(v.index,param.key,effect,STATE_INPUT_PAGE)
            a.state_explorer.explanations+=1
        }
    }
    p.reveal=true
    if uses {
        if param.contract!=0 { append(&p.rows,State_Row{kind=.Contract,index=int(param.contract)-1}) }
        append(&p.rows,State_Row{kind=.Binding})
        for _,i in param.uses { append(&p.rows,State_Row{kind=.Use,index=i}) }
        return
    }
    for i in first..<len(trace.hops) {
        hop:=trace.hops[i]
        if hop.use.alias_offset!=0 { append(&p.rows,State_Row{kind=.Alias,index=i}) }
        if hop.use.returned.argument!=0 { append(&p.rows,State_Row{kind=.Returned,index=i}) }
        append(&p.rows,State_Row{kind=.Hop,index=i})
    }
    if trace.more { append(&p.rows,State_Row{kind=.More}) }
}

state_path_text :: proc(path:[]e.State_Parameter_Step) -> string {
    b:=strings.builder_make(context.temp_allocator)
    for step in path {
        switch step.kind {
        case .Field: strings.write_string(&b,"."); strings.write_string(&b,step.field.field)
        case .Dereference: strings.write_string(&b,"^")
        case .Element: strings.write_string(&b,"[]")
        case .Slice: strings.write_string(&b,"[:]")
        }
    }
    return strings.to_string(b)
}

// Cache only in the field tab. Refresh clears the rows and examples together.
state_through_calls :: proc(p:^State_Page) {
    v:=&p.inputs
    if v.callers.status!=.Ready {
        context.allocator=mem.dynamic_arena_allocator(&p.arena)
        v.callers=e.state_field_examples(v.index,p.result.target)
        if v.callers.status!=.Ready { return }
    }
    v.through=!v.through
    p.filters.gaps=false
    state_filter_rows(p)
}

// The alias evidence is just a byte offset in the declaring procedure. Only
// materialize a line number when the user inspects that step.
state_alias_location :: proc(h:e.State_Parameter_Hop) -> e.Source_Location {
    owner:=h.parameter.key.entry
    loc:=owner.source
    pos:=int(h.use.alias_offset)-1
    if pos<loc.offset || pos>=len(owner.file.src) { return {} }
    before:=owner.file.src[loc.offset:pos]
    loc.line+=strings.count(before,"\n")
    last:=strings.last_index(before,"\n")
    loc.column=len(before)-last if last>=0 else loc.column+len(before)
    loc.offset=pos; loc.end_offset=pos+1
    return loc
}

state_input_source :: proc(p:^State_Page,r:State_Row) -> e.Source_Location {
    v:=&p.inputs
    #partial switch r.kind {
    case .Caller: return e.location(v.callers.examples[r.index].hops[0].call)
    case .Binding: return v.parameter.binding
    case .Use: return e.location(v.parameter.uses[r.index].token)
    case .Returned:
        h:=v.traces[v.effect].hops[r.index]
        _,use:=e.state_return_source(v.index,h.parameter,h.use)
        return e.location(use.token)
    case .Alias,.Hop:
        h:=v.traces[v.effect].hops[r.index]
        if r.kind==.Alias { return state_alias_location(h) }
        if h.call!=nil { return e.location(h.call) }
        return e.location(h.use.token)
    }
    return {}
}

state_input_text :: proc(p:^State_Page,r:State_Row) -> (label,detail:string) {
    v:=&p.inputs
    if r.kind==.More { return "Show next steps",fmt.tprintf("Up to %d more calls",STATE_INPUT_PAGE) }
    if r.kind==.Caller {
        hops:=v.callers.examples[r.index].hops
        param:=hops[0].parameter
        last:=hops[len(hops)-1]
        d:=param.key.entry
        store:=e.location(last.use.token)
        label=fmt.tprintf("%s.%s(%s)",d.package_name,d.name,d.params[param.key.position].name)
        detail=fmt.tprintf("%s:%d:%d · %s",last.parameter.key.entry.name,store.line,store.column,state_count(len(hops)-1,"call"))
        if len(hops)>2 {
            via:=strings.builder_make(context.temp_allocator)
            for h,i in hops[1:len(hops)-1] {
                if i!=0 { strings.write_string(&via," > ") }
                loc:=e.location(h.call)
                strings.write_string(&via,fmt.tprintf("%s:%d:%d",h.parameter.key.entry.name,loc.line,loc.column))
            }
            detail=fmt.tprintf("%s via %s",detail,strings.to_string(via))
        }
        return
    }
    d:=v.parameter.key.entry
    if r.kind==.Binding { return fmt.tprintf("%s.%s(%s)",d.package_name,d.name,p.key.field),"Input declaration" }
    u:^e.State_Parameter_Use
    if r.kind==.Use { u=&v.parameter.uses[r.index] }
    else {
        h:=v.traces[v.effect].hops[r.index]
        d=h.parameter.key.entry; u=h.use
        if r.kind==.Returned {
            callee,returned:=e.state_return_source(v.index,h.parameter,u)
            d=callee.key.entry; u=returned
        }
    }
    loc:=state_input_source(p,r)
    if u.call!=0 && r.kind!=.Alias {
        label=e.source_slice(d.file,v.index.calls[u.call-1].expr)
        if end:=strings.index(label,"\n"); end>=0 { label=label[:end] }
    } else if loc.file!="" && loc.offset>=0 && loc.offset<len(d.file.src) {
        src:=d.file.src
        start:=loc.offset; end:=start
        for start>0 && src[start-1]!='\n' && src[start-1]!=';' && src[start-1]!='{' { start-=1 }
        for end<len(src) && src[end]!='\n' && src[end]!=';' && src[end]!='}' { end+=1 }
        label=strings.trim_space(src[start:end])
    }
    if r.kind==.Alias { return label,fmt.tprintf("Alias in %s",d.name) }
    if u.result!=0 { detail=fmt.tprintf("Returns alias · %s · result %d",d.name,u.result) }
    else if u.reason!=.None { detail=state_reason_label(u.reason) }
    else if u.call!=0 {
        callee:=v.index.parameters[v.index.calls[u.call-1].callee].key
        detail=fmt.tprintf("Call %s.%s(%s)",callee.entry.package_name,callee.entry.name,callee.entry.params[callee.position].name)
    } else {
        action:="Read"
        #partial switch u.kind {
        case .Address: action="Address"
        case .Write: action="Write"
        case .Read_Write: action="Read + write"
        }
        if u.model!=.None {
            detail=fmt.tprintf("%s · %s.%s",action,e.state_model_package(u.model),e.source_slice(d.file,u.token))
        } else { detail=fmt.tprintf("%s · %s",action,d.name) }
    }
    if u.conditional { detail=fmt.tprintf("%s · conditional",detail) }
    if u.deferred { detail=fmt.tprintf("%s · deferred",detail) }
    return
}
