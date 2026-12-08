package main

import "core:fmt"
import "core:strings"
import e "../engine"
import ui "../ui"

memory_release_detail :: proc(a:^Editor,path:e.Memory_Evidence) -> string {
    reasons:=path.release_reasons
    parts:=make([dynamic]string,context.temp_allocator)
    if .Conditional in reasons {
        condition:=path.release_condition
        if condition.site.source.file!="" {
            append(&parts,fmt.tprintf("Conditional cleanup · %s is %s at %s.",condition.site.text,
                "true" if condition.taken else "false",memory_site_place(a,condition.site)))
        } else {
            condition:=""
            for i:=len(path.steps)-1;i>=0;i-=1 {
                step:=path.steps[i]
                if step.kind!=.Release && step.kind!=.Release_Attempt { continue }
                condition=e.memory_field_guard(&a.cleanup_review.index,a.catalog,step.site); break
            }
            append(&parts,fmt.tprintf("Conditional cleanup · %s.",condition) if condition!="" else "Only some supported paths reach this cleanup.")
        }
    }
    if .Address in reasons { append(&parts,"The view may start inside the allocation. Only a base address can establish release.") }
    if .Tracker_Record in reasons { append(&parts,"Allocator-dependent cleanup · the tracker may have lost the allocation record before this free.") }
    else if .Resize_Route in reasons { append(&parts,"Allocator-dependent cleanup · the analyzer could not establish that this handle frees the storage returned by resize.") }
    else if .Allocation_Order in reasons { append(&parts,"Allocator-dependent cleanup · the effect of an individual free depends on allocation order.") }
    else if .Allocator in reasons { append(&parts,"Allocator-dependent cleanup · the analyzer could not establish that the supplied allocator retires this allocation.") }
    if .Object_Identity in reasons { append(&parts,"Uncertain object identity · the released value may refer to a different object.") }
    if len(parts)==0 && path.fate==.Possibly_Released {
        append(&parts,"The analysis found a possible release. This witness does not establish its cause.")
    }
    return strings.join(parts[:]," ",context.temp_allocator)
}

memory_summary_visit :: proc(idx:^e.Cleanup_Index,path:e.Memory_Evidence) -> string {
    for step in path.steps {
        for visit:=e.memory_loop_site(idx,step.site).parent;visit!=0;visit=idx.iterations[visit].loop.parent {
            it:=idx.iterations[visit]
            if it.summary { return fmt.tprintf("Summarized loop visits · %s at loop line %d represents this and later iterations.",e.memory_visit_title(idx,visit),it.loop.source.line) }
        }
    }
    return ""
}

// Match the same indexed fork in both witnesses. Iteration-specific forks
// and call IDs keep different modeled visits and invocations separate.
memory_first_branch_difference :: proc(idx:^e.Cleanup_Index,a,b:e.Memory_Evidence) -> e.Memory_Branch_Witness {
    if a.allocation==b.allocation && a.outcome_record!=0 && a.outcome_record==b.outcome_record &&
       a.branch.site.source.file!="" && a.branch.site==b.branch.site && a.branch.taken!=b.branch.taken { return a.branch }
    other:=make(map[[2]int]int,context.temp_allocator)
    for step in b.steps {
        for p:=step.site.path;p>0;p=idx.paths[p].parent {
            if p not_in idx.type_memory.conditions { continue }
            arm:=idx.paths[p]; key:=[2]int{arm.fork,step.call}
            if prev,ok:=other[key]; ok && prev!=arm.arm { other[key]= -1 } else { other[key]=arm.arm }
        }
    }
    for step in a.steps {
        earliest:e.Memory_Branch_Witness
        for p:=step.site.path;p>0;p=idx.paths[p].parent {
            test,ok:=idx.type_memory.conditions[p]; if !ok { continue }
            arm:=idx.paths[p]; opposite:=other[{arm.fork,step.call}]
            if opposite>0 && opposite!=arm.arm { earliest={test,arm.arm==1} }
        }
        if earliest.site.source.file!="" { return earliest }
    }
    return {}
}

memory_comparison_endpoint :: proc(a:^Editor,path:e.Memory_Evidence) -> string {
    title:=memory_endpoint_title(path)
    if len(path.steps)==0 { return fmt.tprintf("%s · no supported steps",title) }
    site:=path.steps[len(path.steps)-1].site
    if site.source.file=="" { return title }
    if path.stop_reason!="" { title=path.stop_reason }
    return fmt.tprintf("%s · %s · %s",title,memory_first_line(site.text),memory_site_place(a,site))
}

memory_lifecycle_comparison :: proc(a:^Editor,path:e.Memory_Evidence) {
    v:=&a.cleanup_review; ctx:=&a.ui; sel:=path.selection
    if !e.memory_outcome_selection(sel) {
        if path.outcome_record==0 { return }
        sel={.Outcome,path.allocation,path.outcome_record-1}
    }
    peers:=make([dynamic]e.Memory_Evidence_Selection,context.temp_allocator)
    if path.branch.site.source.file!="" {
        peer:=sel; peer.kind=.Outcome if sel.kind==.Other_Branch else .Other_Branch; append(&peers,peer)
    }
    record:=v.overview.allocations[sel.index]
    x:=record.outcomes[sel.outcome]
    for y,oi in record.outcomes {
        if oi!=sel.outcome && y.call==x.call && y.allocator==x.allocator { append(&peers,e.Memory_Evidence_Selection{.Outcome,sel.index,oi}) }
    }
    if len(peers)==0 { return }
    row(ctx,22); ui.disclosure(ctx,"Compare paths for this caller and allocator",&v.compare_paths)
    if !v.compare_paths { return }
    i:=clamp(v.compare_peer,0,len(peers)-1); peer:=peers[i]
    alt:=memory_selected_path(v,{true,peer})
    row(ctx,20); ui.text(ctx,fmt.tprintf("%s · %s",memory_outcome_caller(a,x.call),memory_allocator_name(&v.overview,x.allocator)))
    difference:=memory_first_branch_difference(&v.index,path,alt)
    selected,other:="Selected","Other"
    if difference.site.source.file!="" {
        row(ctx,20); ui.text(ctx,fmt.tprintf("First differing condition · %s · %s",difference.site.text,memory_site_place(a,difference.site)))
        selected=fmt.tprintf("Selected (%s)","true" if difference.taken else "false")
        other=fmt.tprintf("Other (%s)","false" if difference.taken else "true")
    } else {
        y:=record.outcomes[peer.outcome]
        if x.boundary!=0 && y.boundary!=0 && x.boundary!=y.boundary {
            left,right:=v.index.boundaries[x.boundary-1],v.index.boundaries[y.boundary-1]
            row(ctx,20); ui.text(ctx,fmt.tprintf("API condition at %s · %s %s",memory_site_place(a,left.site),left.explanation,right.explanation))
        } else { row(ctx,20); ui.text(ctx,"The witnesses do not establish a first differing source condition.") }
    }
    row(ctx,20); ui.text(ctx,fmt.tprintf("%s · %s",selected,memory_comparison_endpoint(a,path)))
    row(ctx,20); ui.text(ctx,fmt.tprintf("%s · %s",other,memory_comparison_endpoint(a,alt)))
    columns(ctx,1+i32(len(peers)>1)+i32(difference.site.source.file!=""),24)
    if button(ctx,"Follow other path") {
        v.path_choice={true,peer}; v.subject={.Allocation,sel.index}
        v.path_step=len(alt.steps)-1; v.has_site=v.path_step>=0; v.site_reset= -1; v.compare_peer=0
        if v.has_site { v.site=alt.steps[v.path_step].site }
    }
    if difference.site.source.file!="" && button(ctx,"Inspect condition") {
        v.site=difference.site; v.has_site=true; v.site_reset= -1; v.path_step= -1
    }
    if len(peers)>1 && button(ctx,fmt.tprintf("Next alternative (%d/%d)",i+1,len(peers))) { v.compare_peer=(i+1)%len(peers) }
}
