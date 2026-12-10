package engine

import "core:fmt"
import "core:slice"
import ast "core:odin/ast"

// Keep the handles, not a procedure-wide allocator label. The same formal
// value can have a different source at every incoming call.
Allocator_Context_Kind :: enum { Override, Restore, Argument, Default, Explicit, Allocate, Growth, Reset }
Allocator_Context_Event :: struct {
    kind:Allocator_Context_Kind,
    site:Cleanup_Site,
    value:int,
    detail:string,
    call:int,
}
allocator_event :: proc(r:^Cleanup_Reader,kind:Allocator_Context_Kind,site:Cleanup_Site,value:int,detail:="",call:=0) {
    append(&r.b.index.context_events,Allocator_Context_Event{kind,site,value,detail,call})
}

allocator_scope_exit :: proc(parent,child:^Cleanup_Reader,extent:^ast.Stmt) {
    if extent==nil || parent.context_values==child.context_values { return }
    site:=memory_source_site(child,extent,"",0)
    site.source.line=extent.end.line; site.source.column=max(1,extent.end.column-1)
    site.source.offset=max(site.source.offset,site.source.end_offset-1)
    site.text="Scope exit"
    if parent.ambient!=child.ambient {
        site.label="context.allocator"; allocator_event(child,.Restore,site,parent.ambient)
    }
    if parent.temp!=child.temp {
        site.label="context.temp_allocator"; allocator_event(child,.Restore,site,parent.temp)
    }
}

Allocator_Context_Index :: struct {
    events:map[int][dynamic]Allocator_Context_Event,
    calls:map[Source_Location][dynamic]int,
    workers:map[int]bool,
    backings:map[int]Cleanup_Allocation,
    origins:map[int]Allocator_Origin,
}
Allocator_Origin :: struct { id:int, label:string, site:Cleanup_Site }
allocator_context_index :: proc(idx:^Cleanup_Index,o:^Memory_Overview)->(m:Allocator_Context_Index) {
    for ev in idx.context_events {
        rows:=m.events[ev.site.entry]; append(&rows,ev); m.events[ev.site.entry]=rows
    }
    for reset in idx.resets {
        rows:=m.events[reset.site.entry]
        label:="destruction" if reset.destroys else "region end" if reset.scoped else "reset"
        append(&rows,Allocator_Context_Event{kind=.Reset,site=reset.site,value=reset.arena,detail=label})
        m.events[reset.site.entry]=rows
    }
    for _,&events in m.events {
        // Scope changes observe the preceding operation's order.
        slice.stable_sort_by(events[:],proc(a,b:Allocator_Context_Event)->bool {
            if a.site.order!=b.site.order { return a.site.order<b.site.order }
            return a.kind==.Reset && b.kind!=.Reset
        })
    }
    for call,site in idx.call_sites {
        calls:=m.calls[site.source]; append(&calls,call); m.calls[site.source]=calls
    }
    for row in idx.indirect { if row.mode==.Thread { m.workers[row.call]=true } }
    for a in idx.allocations { if a.owns_allocator { m.backings[a.value]=a } }
    for g in o.allocators {
        for seed in g.seeds {
            id:=cleanup_fact_value(seed)
            if id in idx.ambients || id in idx.allocator_parameters { continue }
            m.origins[id]={id,memory_allocator_display(g),g.site}
        }
    }
    for id,site in idx.arena_sites { m.origins[id]={id,site.label,site} }
    m.origins[idx.heap_allocator]={id=idx.heap_allocator,label="Runtime heap"}
    m.origins[idx.temp_allocator]={id=idx.temp_allocator,label="Default thread temp"}
    for id,site in idx.thread_temps { m.origins[id]={id,fmt.aprintf("Worker temp · line %d",site.source.line),site} }
    return
}

Allocator_Hop :: struct { entry,call:int } // call is the incoming occurrence, zero at the root
Allocator_Line :: struct { event:Allocator_Context_Event, origin:Allocator_Origin, matched:bool, backing:Cleanup_Site }
Allocator_Frame :: struct {
    hop:Allocator_Hop,
    ambient,temp:Allocator_Origin,
    worker:bool,
    lines:[dynamic]Allocator_Line,
}

// Restrict reverse parameter edges to the actual sequence of call sites.
// Do not merge other callers or infer an allocator from the current context
// when a descriptor's backing is unknown.
allocator_origin :: proc(idx:^Cleanup_Index,m:^Allocator_Context_Index,path:[]Allocator_Hop,value:int,growth:=false)->(result:Allocator_Origin,backing:Cleanup_Site) {
    Cursor :: struct { id,depth:int, growth:bool }
    seen:=make(map[Cursor]bool,context.temp_allocator)
    todo:=make([dynamic]Cursor,context.temp_allocator)
    append(&todo,Cursor{value,len(path)-1,growth})
    for i:=0;i<len(todo);i+=1 {
        if i>=256 { return {label="Origin search limit"},{} }
        at:=todo[i]
        if seen[at] { continue }
        seen[at]=true
        hop:=path[at.depth]
        found:Allocator_Origin
        if at.growth {
            if a,ok:=m.backings[at.id]; ok {
                if backing.source.file!="" && backing.source!=a.site.source { return {label="Multiple possible backings"},{} }
                backing=a.site
                append(&todo,Cursor{a.arena,at.depth,false}); continue
            }
        } else {
            found=m.origins[at.id]
            if hop.call==0 {
                frame:=idx.allocator_frames[hop.entry]
                if at.id!=0 && at.id==frame.ambient { found={id=at.id,label="Incoming allocator"} }
                if at.id!=0 && at.id==frame.temp { found={id=at.id,label="Incoming temp"} }
                if p,ok:=idx.allocator_parameters[at.id]; ok { found={at.id,fmt.tprintf("Parameter %s",p.site.label),p.site} }
            }
        }
        if found.id!=0 {
            if result.id!=0 && result.id!=found.id { return {label="Multiple possible allocators"},backing }
            result=found; continue
        }
        advanced:=false
        window:=cleanup_edges(idx.backward,at.id)
        for arc in window.arcs {
            edge:=cleanup_bound(window,arc)
            if edge.kind!=.Flow && edge.kind!=.Backing { continue }
            depth:=at.depth
            if edge.call!=0 {
                if depth==0 || edge.call!= -hop.call { continue }
                depth-=1
            }
            advanced=true; append(&todo,Cursor{edge.to,depth,at.growth})
        }
        if !advanced { return {label="Unresolved origin"},backing }
    }
    if result.id==0 { result.label="Unresolved origin" }
    return
}

allocator_context_path :: proc(idx:^Cleanup_Index,m:^Allocator_Context_Index,path:[]Allocator_Hop)->(frames:[dynamic]Allocator_Frame) {
    used:=make(map[int]bool,context.temp_allocator)
    for hop,i in path {
        frame:=Allocator_Frame{hop=hop,worker=m.workers[hop.call]}
        incoming,ok:=idx.allocator_frames[hop.entry]
        if !ok || i>0 && hop.call==0 {
            frame.ambient.label="Unresolved"; frame.temp.label="Unresolved"; append(&frames,frame); continue
        }
        frame.ambient,_=allocator_origin(idx,m,path[:i+1],incoming.ambient)
        frame.temp,_=allocator_origin(idx,m,path[:i+1],incoming.temp)
        used[frame.ambient.id]=true; used[frame.temp.id]=true
        events:=m.events[hop.entry]
        for ev in events {
            if ev.call!=0 && i+1<len(path) && ev.call!=path[i+1].call { continue }
            origin,backing:=allocator_origin(idx,m,path[:i+1],ev.value,ev.kind==.Growth)
            if ev.kind!=.Reset { used[origin.id]=true }
            append(&frame.lines,Allocator_Line{event=ev,origin=origin,backing=backing})
        }
        append(&frames,frame)
    }
    for &frame in frames {
        for &line in frame.lines {
            line.matched=line.event.kind==.Reset && line.origin.id!=0 && used[line.origin.id]
        }
    }
    return
}
