package main

import "core:slice"
import "core:strings"
import e "../engine"
import ui "../ui"

Source_Memory :: struct {
    catalog:^e.Catalog,
    entry:^e.Catalog_Entry,
    anchor,pending:int, // One-based byte offsets in the whole file.
    verified:bool,
}

source_memory_available :: proc(a:^Editor) -> bool {
    return a.view_mode==.Source && a.source_view_content.available && strings.has_suffix(a.source_view_content.file,".odin")
}

source_memory_active :: proc(a:^Editor) -> bool {
    return source_memory_available(a) && a.memory_view.enabled
}

source_memory_entry_at :: proc(a:^Editor,offset:int) -> ^e.Catalog_Entry {
    if a.catalog==nil || offset<0 { return nil }
    context.allocator=context.temp_allocator
    file:=e.canonical_path(a.source_view_content.file)
    best:^e.Catalog_Entry
    for &entry in a.catalog.entries {
        loc:=entry.source
        if entry.kind!=.Procedure || offset<loc.offset || offset>=loc.end_offset { continue }
        same:=loc.file==a.source_view_content.file || loc.file==file
        when ODIN_OS==.Windows { same=same || strings.equal_fold(loc.file,file) }
        if same && (best==nil || loc.end_offset-loc.offset<best.source.end_offset-best.source.offset) { best=&entry }
    }
    return best
}

source_memory_focus :: proc(a:^Editor,offset:int,select_step:=false) {
    if a.source_memory.anchor!=offset+1 {
        a.source_memory={anchor=offset+1}
    }
    if select_step { a.source_memory.pending=offset+1 }
}

source_memory_message :: proc(a:^Editor,message:string) {
    v:=&a.memory_view
    if v.valid || v.source_entry!=nil || v.graph!=0 { memory_forget(v) }
    v.trace={message=message}
}

source_memory_prepare :: proc(a:^Editor) {
    if a.catalog==nil { source_memory_message(a,"Waiting for source indexing."); return }
    m:=&a.source_memory; c:=a.source_view_content; v:=&a.memory_view
    if m.catalog!=a.catalog {
        m.catalog=a.catalog; m.verified=false
        offset:=m.anchor-1
        if offset<0 {
            selection:=a.source_view_selection
            if !c.whole_file { offset=c.first_offset }
            if selection.kind==.Node && selection.source.file==c.file { offset=selection.source.offset }
            if a.source_location.file==c.file && a.source_location.offset>0 { offset=a.source_location.offset }
            if offset>=0 && selection.kind==.Node { m.pending=offset+1 }
        }
        m.entry=source_memory_entry_at(a,offset)
    }
    entry:=m.entry
    if entry==nil { source_memory_message(a,"Click a procedure in Source to trace its memory lifetimes."); return }
    if !e.ensure_entry_syntax(a.catalog,entry) {
        source_memory_message(a,"Waiting for indexed procedure syntax."); return
    }
    if entry.body==nil || entry.file==nil { source_memory_message(a,"No indexed procedure body is available."); return }
    if !m.verified {
        end:=c.first_offset+len(c.text)
        if end>len(entry.file.src) || c.whole_file && end!=len(entry.file.src) || c.text!=entry.file.src[c.first_offset:end] {
            source_memory_message(a,"The source has changed. Refresh the index to trace its memory lifetimes."); return
        }
        if !c.whole_file && (c.first_offset>entry.source.offset || end<entry.source.end_offset) {
            // A node excerpt needs the enclosing procedure to show its other steps.
            focus:=m^; focus.anchor=entry.source.offset+1
            set_source_view_content(a,source_content_for_entry(entry)); m^=focus
        }
        m.verified=true
    }
    memory_ensure_trace(a,nil,entry,true)
    if v.valid && m.pending>0 {
        offset:=m.pending-1; m.pending=0
        marks:=source_memory_marks(v,offset,offset+1)
        hit,_,_:=source_memory_hit(v,marks,offset,offset+1)
        if hit.step>=0 { memory_jump(a,hit.step,hit.track,hit.span.offset!=offset) }
    }
}

Source_Memory_Mark :: struct {
    span:e.Source_Location,
    step,track:int,
    event:Maybe(Memory_Mark),
}

source_memory_span :: proc(step:e.Memory_Step) -> e.Source_Location {
    return step.source_span if step.source_span.file!="" else step.source
}

source_memory_event :: proc(t:^e.Memory_Trace,at,track,reference:int) -> Maybe(Memory_Mark) {
    if track<=0 || track>=len(t.tracks) { return nil }
    step:=&t.steps[at]; lane:=&t.tracks[track]
    related:=reference==0 || memory_same_lane_binding(t,reference,track)
    if !related { return nil }
    if slice.contains(step.prior_hazards[:],track) { return Memory_Mark.PossibleWarning }
    if slice.contains(step.hazards[:],track) { return Memory_Mark.Warning }
    if at==lane.last { return Memory_Mark.End }
    if at==lane.uncertain { return Memory_Mark.Uncertain }
    if at==lane.first { return Memory_Mark.Existing if lane.incoming else Memory_Mark.Start }
    if reference>0 || step.track==track || slice.contains(step.uses[:],track) { return Memory_Mark.Reference }
    return nil
}

source_memory_event_rank :: proc(event:Maybe(Memory_Mark)) -> int {
    switch event.? or_else .OpenEnd {
    case .Warning: return 6
    case .PossibleWarning: return 5
    case .End: return 4
    case .Uncertain: return 3
    case .Start,.Existing: return 2
    case .Reference: return 1
    case .OpenEnd: return 0
    }
    return 0
}

source_memory_marks :: proc(v:^Memory_View,start,end:int) -> []Source_Memory_Mark {
    t:=&v.trace; marks: [dynamic]Source_Memory_Mark
    context.allocator=context.temp_allocator
    for step,i in t.steps {
        span:=source_memory_span(step)
        if span.file=="" || span.end_offset<=start || span.offset>=end { continue }
        event:=source_memory_event(t,i,v.track,0)
        pin:=source_memory_event(t,i,v.pin,0)
        if source_memory_event_rank(pin)>source_memory_event_rank(event) { event=pin }
        track:=step.track
        if track==0 && len(step.uses)==1 { track=step.uses[0] }
        append(&marks,{span,i,track,event})
    }
    for ref in t.source_refs {
        span:=ref.source
        if span.end_offset<=start || span.offset>=end || ref.step>=len(t.steps) { continue }
        track:=ref.track
        if memory_same_lane_binding(t,ref.track,v.track) { track=v.track }
        else if memory_same_lane_binding(t,ref.track,v.pin) { track=v.pin }
        event:=source_memory_event(t,ref.step,v.track,ref.track)
        pin:=source_memory_event(t,ref.step,v.pin,ref.track)
        if source_memory_event_rank(pin)>source_memory_event_rank(event) { event=pin }
        append(&marks,{span,ref.step,track,event})
    }
    return marks[:]
}

source_memory_hit :: proc(v:^Memory_View,marks:[]Source_Memory_Mark,start,end:int) -> (hit:Source_Memory_Mark,event:Maybe(Memory_Mark),selected:bool) {
    hit.step= -1
    width:=max(int); rank:= -1
    for mark in marks {
        if mark.span.end_offset<=start || mark.span.offset>=end { continue }
        selected=selected || mark.step==v.cursor
        if source_memory_event_rank(mark.event)>source_memory_event_rank(event) { event=mark.event }
        size:=mark.span.end_offset-mark.span.offset
        priority:=0
        step:=v.trace.steps[mark.step]
        if step.iteration==v.trace.steps[v.cursor].iteration { priority+=2 }
        if mark.step==v.cursor { priority+=1 }
        if size<width || size==width && priority>rank { hit=mark; width=size; rank=priority }
    }
    return
}

source_memory_color :: proc(event:Memory_Mark,ctx:^ui.Context) -> ui.Color {
    switch event {
    case .Warning,.End: return MEMORY_END
    case .PossibleWarning,.Uncertain: return MEMORY_UNCERTAIN
    case .Existing: return MEMORY_EXISTING
    case .Reference: return ctx.style.colors[.TITLE_TEXT]
    case .Start,.OpenEnd: return MEMORY_LIVE
    }
    return MEMORY_LIVE
}
