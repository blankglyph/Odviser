package main

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import e "../engine"

State_Result_View :: enum { Direct, Calls, Diagnostics }
State_Filters :: struct { writes,reads,initializers,addresses,local:bool }
State_Row_Kind :: enum { Group, Site, Candidate, Gap, Exclusion, Contract, Binding, Use, Alias, Returned, Hop, More, Caller }
State_Row :: struct {
    kind:State_Row_Kind,
    index:int, // group (-1 for package), occurrence, gap or exclusion
    count:int,
}

state_group :: proc(p:^State_Page,index:int) -> ^e.State_Group {
    if index<0 { return &p.result.package_initialization }
    return &p.result.procedures[index]
}

state_visible :: proc(f:State_Filters,s:^e.State_Site) -> bool {
    if !f.local && s.root==.Local { return false }
    switch s.kind {
    case .Write: return f.writes
    case .Read_Write: return f.writes || f.reads
    case .Read: return f.reads
    case .Initialize: return f.initializers
    case .Address: return f.addresses
    }
    return false
}

// Each view has its own selection. Only the direct view uses the site filters.
state_select_view :: proc(p:^State_Page,view:State_Result_View) {
    if view==p.view || view==.Calls && p.result.target.field=="" { return }
    p.view_selection[p.view]=p.selected
    p.view=view
    p.selected=-1
    state_filter_rows(p)
    p.selected=clamp(p.view_selection[view],0,max(0,len(p.rows)-1))
}

// Rebuild on query, filter or expansion changes only. Drawing and resizing
// address visible rows directly, without scanning the result or the project.
state_filter_rows :: proc(p:^State_Page) {
    context.allocator=mem.dynamic_arena_allocator(&p.arena)
    previous:=State_Row{index= -2}
    if p.selected>=0 && p.selected<len(p.rows) { previous=p.rows[p.selected] }
    clear(&p.rows)
    p.visible_procedures=0; p.visible_sites=0
    q:=&p.result
    if p.contracts {
        for &check,i in p.review.contracts {
            if p.issues_only && check.status==.Verified { continue }
            append(&p.rows,State_Row{kind=.Contract,index=i})
        }
    } else if p.view==.Calls {
        // Build examples lazily, including after refreshing an open Calls view.
        if p.inputs.callers.status!=.Ready {
            p.inputs.callers=e.state_field_examples(p.inputs.index,q.target)
        }
        for _,i in p.inputs.callers.examples { append(&p.rows,State_Row{kind=.Caller,index=i}) }
    } else if p.view==.Diagnostics {
        name:=q.target.field if q.target.field!="" else q.target.owner.name
        for gap,i in q.project_gaps {
            if gap.destination==name { append(&p.rows,State_Row{.Candidate,i,0}) }
        }
        for gap,i in q.project_gaps {
            if gap.destination!=name { append(&p.rows,State_Row{.Gap,i,0}) }
        }
        for _,i in q.scope.excluded { append(&p.rows,State_Row{.Exclusion,i,0}) }
    } else {
        for i in -1..<len(q.procedures) {
            group:=state_group(p,i)
            head:=len(p.rows)
            count:=0
            folded:=p.folded[group.entry]
            for pos in group.indices {
                s:=q.occurrences[pos].site
                if !state_visible(p.filters,s) { continue }
                if count==0 { append(&p.rows,State_Row{.Group,i,0}) }
                count+=1
                if !folded { append(&p.rows,State_Row{.Site,pos,0}) }
            }
            if count==0 { continue }
            p.rows[head].count=count
            p.visible_sites+=count
            if i>=0 { p.visible_procedures+=1 }
        }
    }
    p.selected=0
    for r,i in p.rows {
        if r.kind==previous.kind && r.index==previous.index { p.selected=i; break }
    }
    p.reveal=true
}

state_row_source :: proc(p:^State_Page,row:State_Row) -> e.Source_Location {
    switch row.kind {
    case .Site: return p.result.occurrences[row.index].site.source
    case .Candidate,.Gap: return p.result.project_gaps[row.index].source
    case .Contract:
        if p.contracts { return p.review.contracts[row.index].source }
        return p.inputs.index.contracts[row.index].source
    case .Binding,.Use,.Alias,.Returned,.Hop,.Caller: return state_input_source(p,row)
    case .Group,.Exclusion,.More:
    }
    return {}
}

state_activate_row :: proc(a:^Editor,p:^State_Page,index:int,new_tab:bool) {
    if index<0 || index>=len(p.rows) { return }
    p.selected=index
    r:=p.rows[index]
    if r.kind==.More { state_input_rows(a,p,p.inputs.effect,false,true); return }
    if r.kind==.Contract && p.contracts && !new_tab {
        check:=&p.review.contracts[r.index]
        if check.key.entry==nil {
            a.status="Saved input no longer matches. Select Remove saved to forget this expectation."
            return
        }
        if check.status!=.Invalid && check.key in p.inputs.index.by_parameter {
            state_request(a,{parameter=check.key})
            return
        }
    }
    if r.kind==.Caller {
        state_request(a,{example=r.index+1})
        return
    }
    if r.kind==.Group {
        context.allocator=mem.dynamic_arena_allocator(&p.arena)
        d:=state_group(p,r.index).entry
        p.folded[d]=!p.folded[d]
        state_filter_rows(p)
        return
    }
    loc:=state_row_source(p,r)
    if loc.file=="" || loc.line<=0 {
        a.status="No source span is available for this item."
        return
    }
    a.tabs.request={kind=.StateSite,definition={source=loc},new_source_tab=new_tab}
}

state_site_text :: proc(row:e.State_Occurrence) -> (code,detail:string) {
    s:=row.site
    action:="Write"
    switch s.kind {
    case .Read: action="Read"
    case .Write:
    case .Read_Write: action="Read + write"
    case .Initialize: action="Initialize"
    case .Address: action="Address"
    }
    if row.evidence==.Whole_Value { action="Whole-value replacement" }
    code=s.path
    if s.assignment!=nil {
        for lhs in s.assignment.lhs {
            if lhs.pos.offset<=s.source.offset && s.source.offset<lhs.end.offset {
                code=e.source_slice(s.entry.file,lhs)
                break
            }
        }
    }
    if s.kind==.Address { code=fmt.tprintf("&%s",code) }
    if row.op!="" || row.rhs!="" {
        code=fmt.tprintf("%s %s %s",code,row.op if row.op!="" else "=",short_text(row.rhs,220))
    }
    for sep in ([]string{"\n","\r","\t"}) { code,_=strings.replace_all(code,sep," ",context.temp_allocator) }
    detail=fmt.tprintf("%s · %v%s%s",action,s.root," · conditional" if s.conditional else ""," · deferred" if s.deferred else "")
    return
}

state_row_text :: proc(p:^State_Page,r:State_Row) -> (label,detail:string) {
    q:=&p.result
    switch r.kind {
    case .Binding,.Use,.Alias,.Returned,.Hop,.More,.Caller: label,detail=state_input_text(p,r)
    case .Contract:
        checks:=p.review.contracts if p.contracts else p.inputs.index.contracts
        check:=&checks[r.index]
        d:=check.key.entry
        if d==nil {
            saved:=p.review.saved[r.index]
            return fmt.tprintf("Invalid · %s.%s(%s)",saved.package_name,saved.procedure,saved.parameter),
                fmt.tprintf("%s · input %d · %s",saved.file,saved.input,check.problem)
        }
        label=fmt.tprintf("%v · %s.%s(%s)",check.status,d.package_name,d.name,check.name)
        detail=check.problem
        if detail=="" {
            if p.contracts {
                param:=&p.inputs.index.parameters[p.inputs.index.by_parameter[check.key]]
                detail=state_effect_label(param.effect)
                if param.returns_alias { detail=fmt.tprintf("%s · Returns alias",detail) }
            } else { detail="Read-only contract" }
        }
        if p.contracts && r.index in p.review.saved { detail=fmt.tprintf("Saved · %s",detail) }
    case .Group:
        d:=state_group(p,r.index).entry
        label="Package initialization" if d==nil else fmt.tprintf("%s.%s",d.package_name,d.name)
        detail=fmt.tprintf("%d site%s",r.count,"" if r.count==1 else "s")
    case .Site: label,detail=state_site_text(q.occurrences[r.index])
    case .Candidate,.Gap:
        gap:=q.project_gaps[r.index]
        label=gap.reason
        detail="Possible destination · spelling only" if r.kind==.Candidate else "Project diagnostic"
        if gap.entry!=nil { label=fmt.tprintf("%s · %s",gap.entry.name,gap.reason) }
    case .Exclusion:
        x:=q.scope.excluded[r.index]
        label=x.path; detail=fmt.tprintf("Excluded · %v",x.reason)
    }
    loc:=state_row_source(p,r)
    if r.kind==.Caller { label=fmt.tprintf("%s · %s:%d:%d",label,filepath.base(loc.file),loc.line,loc.column) }
    else if loc.file!="" { detail=fmt.tprintf("%s:%d · %s",filepath.base(loc.file),loc.line,detail) }
    return
}
