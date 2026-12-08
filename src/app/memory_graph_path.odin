package main

import "core:fmt"
import "core:mem"
import e "../engine"
import ui "../ui"

Memory_Path_Choice :: struct { valid:bool, selection:e.Memory_Evidence_Selection }
// Each investigation tab remembers the exact overview row and its own position.
// Indices and source spans are valid only for the generation that supplied them.
Memory_Graph_Path :: struct {
    generation,step:int, choice:Memory_Path_Choice,
    section:Overview_Section, item:int, site:e.Cleanup_Site, subject:e.Memory_Reset_Subject,
    filter:Memory_List_Filter, group:string, scroll:i32,
    type_field,type_write:int,
    type_section:Memory_Field_Section,
    page:Memory_Page, map_pick:Memory_Map_Pick,
}
memory_graph_bookmark :: proc(v:^Cleanup_Review_View) -> Memory_Graph_Path {
    list:=&v.lists[v.overview_section]
    return {v.generation,v.path_step,v.path_choice,v.overview_section,v.item,v.site,v.subject,list.filter,v.group,list.scroll,v.type_field,v.type_write,v.type_section,v.page,v.map_pick}
}
memory_path_current :: proc(a:^Editor,path:Memory_Graph_Path) -> bool {
    v:=&a.cleanup_review
    return path.choice.valid && v.ready && v.catalog==a.catalog && v.tests==a.include_tests && v.generation==path.generation
}
memory_restore_bookmark :: proc(a:^Editor,path:Memory_Graph_Path) {
    if !memory_path_current(a,path) { return }
    v:=&a.cleanup_review
    memory_switch_list(v,path.section)
    // Parking an investigation must leave the current search intact.
    list:=&v.lists[path.section]
    list.scroll=path.scroll; list.restore_scroll=true; list.reveal=true
    v.group=""
    if path.group!="" && path.filter.group==list.filter.group {
        list.open[{path.filter.group,path.group}]=true
        v.group=path.group
    }
    v.type_field=path.type_field; v.type_write=path.type_write; v.type_section=path.type_section
    v.item=path.item; v.site=path.site; v.has_site=true
    v.subject=path.subject; v.site_reset= -1
    v.page=.Map if path.page==.Map else .Overview; v.map_pick=path.map_pick
    v.path_choice=path.choice; v.path_step=path.step
}
memory_selected_path :: proc(v:^Cleanup_Review_View,choice:Memory_Path_Choice) -> e.Memory_Evidence {
    if path,ok:=v.paths[choice.selection]; ok { return path }
    context.allocator=memory_scope_allocator(v)
    if v.lookup.index==nil { v.lookup=e.memory_evidence_index(&v.index,&v.overview) }
    path:=e.memory_evidence(&v.lookup,choice.selection); v.paths[choice.selection]=path
    return path
}
memory_path_start :: proc(path:e.Memory_Evidence,site:e.Cleanup_Site) -> int {
    match:= -1
    for s,i in path.steps {
        if s.site.entry!=site.entry || s.site.source!=site.source || s.site.path!=site.path { continue }
        if s.kind==.Result || s.kind==.Field_Store || s.kind==.Container_Store || s.kind==.Allocation { return i }
        match=i
    }
    return match
}

cleanup_source_node :: proc(g:^e.Graph,source:e.Source_Location) -> e.Id {
    best:=e.Id(0); size:=max(int)
    for &n in g.nodes {
        if n.source.file==source.file && n.source.offset<=source.offset && n.source.end_offset>=source.end_offset &&
           n.source.end_offset-n.source.offset<size && !e.hidden_scope_entry(g,&n) {
            best=n.id; size=n.source.end_offset-n.source.offset
        }
    }
    return best
}

open_memory_site :: proc(a:^Editor,request:Tab_Request) {
    link:=request.path; target:=request.definition
    if link.choice.valid {
        if !memory_path_current(a,link) { return }
        path:=memory_selected_path(&a.cleanup_review,link.choice)
        if link.step<0 { link.step=memory_path_start(path,link.site) }
        if link.step>=0 && link.step<len(path.steps) {
            site:=path.steps[link.step].site
            target.entry=&a.catalog.entries[site.entry]; target.source=site.source; target.file=target.entry.file
        } else if len(path.steps)==0 || target.entry==nil { return }
    }
    entry:=target.entry
    if target.source.file=="" && entry!=nil { target.source=entry.source }
    if target.source.file=="" {
        a.status="This memory event has no source location."
        return
    }
    destination:=request.memory_destination.? or_else a.memory_investigation_view
    if destination==.VisualCode && entry!=nil && entry.kind==.Type && e.ensure_entry_syntax(a.catalog,entry) {
        new_editor_tab(a); a.view_mode=.VisualCode; open_type_root(a,entry); return
    }
    visual:=destination==.VisualCode && entry!=nil && e.ensure_entry_syntax(a.catalog,entry) && entry.body!=nil
    mode:=View_Mode.VisualCode if visual else .Source
    tab_index:= -1
    if link.choice.valid {
        for tab,i in a.tabs.items {
            tab_mode:=a.view_mode if i==a.tabs.active else tab.content.view_mode
            if tab_mode==mode && tab.path.generation==link.generation && tab.path.choice==link.choice { tab_index=i; break }
        }
    }
    if tab_index<0 { new_editor_tab(a) } else { switch_editor_tab(a,tab_index) }
    a.tabs.items[a.tabs.active].path=link
    a.catalog_reveal_workspace=true
    if !visual {
        if open_memory_source(a,target) && destination==.VisualCode {
            a.status="This site has no Visual Code graph. Opened its source."
        }
        return
    }
    if a.view_mode!=.VisualCode || !a.viewing || a.body_source!=entry.source || a.body_entry_key!=entry.key {
        a.view_mode=.VisualCode; open_body(a,entry)
    }
    best:=cleanup_source_node(&a.view,target.source); a.tabs.items[a.tabs.active].path_node=best
    if best!=0 {
        focus_flow_node(a,best)
    } else {
        a.selected=0; clear(&a.selection)
        a.status="The source span has no corresponding node in this procedure graph."
    }
}

memory_step_name :: proc(kind:e.Memory_Evidence_Kind) -> string {
    switch kind {
    case .Allocator: return "Allocator"
    case .Allocation: return "Allocation"
    case .Assignment: return "Assignment"
    case .Field_Store: return "Field store"
    case .Container_Remove: return "Removed from container"
    case .Static_Storage: return "Static storage"
    case .Local_Storage: return "Local storage declared"
    case .Backing_Borrow: return "Address in backing storage"
    case .Backing_Move: return "Backing may move"
    case .Container_Store: return "Container store"
    case .Element: return "Element"
    case .Argument: return "Call argument"
    case .Return: return "Return"
    case .Result: return "Call result"
    case .Call_Write: return "Write through call"
    case .Callback: return "Callback handoff"
    case .Thread: return "Thread handoff"
    case .Invalid_Wait: return "Wait on a self-cleaning thread handle"
    case .Payload_Copy: return "Value copied into worker"
    case .Completion_Check: return "Possible completion"
    case .Completion: return "Worker completion"
    case .Cancellation: return "Cancellation or removal"
    case .Scope_End: return "End of local storage"
    case .Condition: return "Condition"
    case .Release: return "Release"
    case .Release_Attempt: return "Release attempt"
    case .Reset: return "Reset"
    case .Use: return "Use"
    case .Drop: return "Inferred drop"
    case .Loop_Back: return "Next loop iteration"
    case .Ownership_Transfer: return "External ownership transfer"
    case .Opaque_Call: return "Opaque call"
    case .Allocator_Lifetime: return "Allocator lifetime"
    case .Warning: return "Warning"
    }
    return ""
}
memory_lifetime_detail :: proc(a:^Editor,lifetime:e.Memory_Lifetime_Evidence) -> string {
    label:=e.memory_lifetime_label(lifetime.state)
    if lifetime.reset>0 {
        site:=a.cleanup_review.index.resets[lifetime.reset-1].site
        return fmt.tprintf("%s · %s · %s",label,memory_site_place(a,site),memory_first_line(site.text))
    }
    if lifetime.state==.Incomplete { return fmt.tprintf("%s · %s",label,memory_path_end(lifetime.stop)) }
    return memory_path_end(lifetime.stop)
}
memory_path_end :: proc(stop:e.Memory_Evidence_Stop) -> string {
    switch stop {
    case .Complete: return ""
    case .No_Release_Observed: return "No release was observed after the last supported reference."
    case .Allocator_Managed: return "The search completed without tracing a matching reset on this path."
    case .Opaque_Call: return "The called code has unknown effects after this handoff."
    case .External_Result: return "The result leaves the indexed project."
    case .Shared_Storage: return "Shared storage prevents identifying the next object."
    case .Async_Order: return "The order after this asynchronous transfer is unknown."
    case .Unknown_Origin: return "The origin of this value could not be established."
    case .Unknown_Continuation: return "No further step could be established for this instance."
    case .Search_Limit: return "The search budget for this evidence was exhausted."
    case .Invalid_Selection: return "This selection is unavailable."
    }
    return ""
}
memory_graph_identity :: proc(a:^Editor,path:e.Memory_Evidence) {
    ctx:=&a.ui; v:=&a.cleanup_review
    row(ctx); ui.text(ctx,memory_assessment(v,path))
    if path.ownership>0 {
        item:=v.index.ownership[path.ownership-1]
        row(ctx); ui.label(ctx,fmt.tprintf("%v · %s (%s)",item.state,item.field,item.flag))
        if test:=e.cleanup_guard_parameter(&v.index,a.catalog,item.site); test!="" { row(ctx); ui.label(ctx,fmt.tprintf("When %s",test)) }
        if item.default_flag { row(ctx); ui.label(ctx,"The record initializes the flag to false.") }
        if item.release_disabled { row(ctx); ui.label(ctx,"Another condition skips this release.") }
    }
    async_row:=-1
    if path.selection.kind==.Async { async_row=path.selection.index }
    if path.selection.kind==.Warning && v.overview.warnings[path.selection.index].kind==.Async_Lifetime { async_row=v.overview.warnings[path.selection.index].async_row }
    borrow:=path.selection.index if path.selection.kind==.Borrow else -1
    if path.selection.kind==.Warning { borrow=v.overview.warnings[path.selection.index].borrow_row-1 }
    allocator_applicable:=true
    if borrow>=0 {
        item:=v.overview.borrows[borrow]; row(ctx); ui.label(ctx,e.memory_borrow_label(item.state))
        if detail:=e.memory_borrow_detail(item); detail!="" { row(ctx,42); ui.text(ctx,detail) }
        allocator_applicable=item.allocation>=0
    }
    if async_row>=0 {
        item:=v.overview.async_lifetimes[async_row]
        row(ctx); ui.label(ctx,e.memory_async_state_label(item.state))
        allocator_applicable=item.allocation>=0
        if item.member!="" { row(ctx); ui.text(ctx,fmt.tprintf("The delivered field %s refers to this storage.",item.member)) }
        if item.state==.Overlap {
            row(ctx); ui.text(ctx,"No completion was established before this retirement. The consumer may still access the storage.")
        }
    }
    if path.call!=0 {
        call:=v.index.call_sites[path.call]
        row(ctx); ui.label(ctx,fmt.tprintf("Caller  %s · line %d",a.catalog.entries[call.entry].name,call.source.line))
    }
    if path.selection.kind!=.Ownership && allocator_applicable {
        row(ctx); ui.label(ctx,fmt.tprintf("Allocator  %s",e.memory_allocator_display(v.overview.allocators[path.allocator]) if path.allocator>=0 else "unresolved"))
    }
    if path.lifetime.state!=.None { row(ctx,42); ui.text(ctx,memory_lifetime_detail(a,path.lifetime)) }
    if why:=memory_release_detail(a,path); why!="" { row(ctx,20); ui.text(ctx,why) }
    else if path.possible { row(ctx); ui.label(ctx,"Possible outcome") }
    if visit:=memory_summary_visit(&v.index,path); visit!="" { row(ctx,20); ui.text(ctx,visit) }
}
memory_path_controls :: proc(a:^Editor) {
    if a.tabs.active<0 || a.tabs.active>=len(a.tabs.items) { return }
    link:=a.tabs.items[a.tabs.active].path
    if !memory_path_current(a,link) { return }
    v:=&a.cleanup_review; ctx:=&a.ui; path:=memory_selected_path(v,link.choice)
    row(ctx); ui.heading(ctx,"Memory path")
    memory_graph_identity(a,path)
    if link.step>=0 && link.step<len(path.steps) {
        s:=path.steps[link.step]
        row(ctx); ui.heading(ctx,fmt.tprintf("%d of %d · %s",link.step+1,len(path.steps),memory_step_name(s.kind)))
        row(ctx); ui.label(ctx,memory_site_place(a,s.site))
        row(ctx); ui.text(ctx,short_text(s.site.text,140))
        memory_invalidation_button(a,s.site)
        expected:=a.tabs.items[a.tabs.active].path_node
        if a.view_mode==.Source || expected!=0 && (a.body_source!=a.catalog.entries[s.site.entry].source || a.selected!=expected) {
            row(ctx); if button(ctx,"Show this step") { request_memory_path_step(a,link) }
        } else if expected==0 {
            row(ctx); ui.text(ctx,"No graph node covers this step's source span.")
        }
        if condition:=e.cleanup_guard_parameter(&v.index,a.catalog,s.site); condition!="" {
            row(ctx); ui.text(ctx,fmt.tprintf("When %s",condition))
        } else if s.site.guard!=e.GUARD_TRUE { row(ctx); ui.label(ctx,"Conditional step") }
    }
    if link.step<0 && len(path.steps)>0 { row(ctx,42); ui.text(ctx,"Next step opens the first supported site on this path.") }
    if link.step==len(path.steps)-1 {
        row(ctx,42); ui.text(ctx,memory_branch_note(path))
        if reason:=memory_trace_reason(path); reason!="" {
            if link.step>=0 { row(ctx); ui.label(ctx,fmt.tprintf("Last supported step · %s",memory_endpoint_location(path.steps[link.step].site))) }
            row(ctx,48); ui.text(ctx,reason)
        }
    }
    columns(ctx,2,26)
    for delta in ([2]int{-1,1}) {
        next:=link.step+delta; enabled:=next>=0 && next<len(path.steps)
        opt:ui.Options; if !enabled { opt={.NO_INTERACT} }
        if .SUBMIT in ui.button(ctx,"Previous step" if delta<0 else "Next step",opt=opt) {
            link.step=next; request_memory_path_step(a,link)
        }
    }
    row(ctx); if button(ctx,"Return to overview") {
        f:=&v.lists[link.section].filter
        f.bytes=link.filter.bytes; f.length=link.filter.length
        a.tabs.request={kind=.MemoryOverview}
    }
    memory_path_step_list(a,link,path)
}
