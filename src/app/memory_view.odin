package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Memory_View :: struct {
    enabled, lifetimes_selected, labels, valid, initialized, projected:bool,
    arena:mem.Dynamic_Arena,
    trace:e.Memory_Trace,
    graph, last_node, socket_node, socket:e.Id,
    output, pending_socket:bool,
    source_entry:^e.Catalog_Entry,
    reveal_source:bool,
    choices:map[int]bool, arms:map[int]int,
    generation,path_step:int, choice:Memory_Path_Choice,
    expanded:map[int]bool,
    cursor, track, pin, last_drawn_cursor:int,
}
memory_available :: proc(a:^Editor) -> bool {
    return a.view_mode==.VisualCode && (a.viewing ? a.body_entry_key!="" && strings.has_prefix(a.view_key,"body:") : current_graph(a)!=nil)
}
memory_forget :: proc(v:^Memory_View) {
    v.valid=false; v.graph=0; v.last_node=0; v.socket=0; v.pending_socket=false
    v.source_entry=nil; v.reveal_source=false
    v.cursor=0; v.track=0; v.pin=0; v.last_drawn_cursor= -1
    if v.choices!=nil { clear(&v.choices); clear(&v.arms) }
}
destroy_memory_view :: proc(v:^Memory_View) {
    delete(v.choices); delete(v.arms)
    if v.initialized { mem.dynamic_arena_destroy(&v.arena) }
    v^={}
}
memory_mode_active :: proc(a:^Editor) -> bool {
    return a.memory_view.enabled && (source_memory_available(a) || memory_available(a))
}

MEMORY_MODE_TITLE :: "Memory mode"
MEMORY_MODE_EXIT :: "Exit memory"

memory_button_width :: proc(ctx:^ui.Context) -> i32 {
    return ctx.text_width(ctx.style.font,MEMORY_MODE_EXIT)+20
}

// Reserve the banner space so entering Memory mode never moves the button.
memory_controls_width :: proc(ctx:^ui.Context) -> i32 {
    return memory_button_width(ctx)+ctx.style.spacing+ctx.text_width(ctx.style.font,MEMORY_MODE_TITLE)+34
}

memory_mode_controls :: proc(a:^Editor) {
    ctx:=&a.ui
    slot:=ui.layout_next(ctx)
    active:=memory_mode_active(a)
    width:=min(slot.w,memory_button_width(ctx))
    control:=ui.Rect{slot.x,slot.y,width,slot.h}
    ui.layout_set_next(ctx,control,false)
    if !active {
        if button(ctx,"Memory") {
            a.memory_view.enabled=true
            a.memory_view.lifetimes_selected=true
            if a.view_mode==.Source { a.source_side_tab=.Inspector }
        }
        return
    }

    bar:=ui.Rect{slot.x+width+ctx.style.spacing,slot.y,slot.w-width-ctx.style.spacing,slot.h}
    if bar.w>=24 {
        accent:=ctx.style.colors[.ACCENT]
        ui.draw_surface(ctx,bar,ctx.style.colors[.SELECTION_BG])
        ui.draw_rect(ctx,{bar.x,bar.y,3,bar.h},accent)
        ui.draw_icon(ctx,.MEMORY,{bar.x+6,bar.y+(bar.h-16)/2,16,16},accent)
        if bar.w>=29+ctx.text_width(ctx.style.font,MEMORY_MODE_TITLE) {
            ui.draw_control_text(ctx,MEMORY_MODE_TITLE,{bar.x+24,bar.y,bar.w-24,bar.h},.ACCENT)
        }
    }
    label:=MEMORY_MODE_EXIT if width>=ctx.text_width(ctx.style.font,MEMORY_MODE_EXIT)+8 else "Exit"
    if .SUBMIT in ui.button(ctx,label,opt={.ALIGN_CENTER,.PRIMARY}) {
        a.memory_view.enabled=false
        a.memory_view.lifetimes_selected=false
    }
}

memory_ensure :: proc(a:^Editor,g:^e.Graph) {
    memory_ensure_trace(a,g,nil,a.viewing)
}
memory_ensure_trace :: proc(a:^Editor,g:^e.Graph,entry:^e.Catalog_Entry,projected:bool) {
    v:=&a.memory_view
    entry:=entry
    graph:=e.Id(0); source_entry:^e.Catalog_Entry
    if g!=nil { graph=g.id } else { source_entry=entry }
    if v.graph!=graph || v.projected!=projected || v.source_entry!=source_entry {
        memory_forget(v); v.graph=graph; v.projected=projected; v.source_entry=source_entry
    }
    review:=&a.cleanup_review
    choice:=Memory_Path_Choice{}
    if a.tabs.active>=0 && a.tabs.active<len(a.tabs.items) {
        link:=a.tabs.items[a.tabs.active].path
        if memory_path_current(a,link) { choice=link.choice }
    }
    if v.valid && v.generation==review.generation && v.choice==choice &&
       (!projected || review.ready && review.catalog==a.catalog && review.tests==a.include_tests) { return }
    if g!=nil && projected { entry=visual_code_entry_identity(a,a.body_entry_key,a.body_source) }
    if entry!=nil && a.catalog!=nil && a.catalog.root!="" { prepare_cleanup_review(a) }
    if v.generation!=review.generation || v.choice!=choice {
        pending:=v.pending_socket && v.choice==choice
        socket:=v.socket
        memory_forget(v); v.graph=graph; v.source_entry=source_entry; v.generation=review.generation; v.choice=choice
        if pending { v.pending_socket=true; v.socket=socket }
    }
    if entry!=nil && a.catalog!=nil && a.catalog.root!="" && !review.ready {
        v.valid=false; v.trace={message=cleanup_review_loading_text(review)}
        v.cursor=0; v.track=0; v.pin=0
        return
    }
    if v.valid { return }
    pin_name:=""; pin_offset:= -1; pin_context:=Memory_Path_Choice{}
    if v.pin>0 && v.pin<len(v.trace.tracks) {
        track:=v.trace.tracks[v.pin]
        if x:=track.instance; x!=nil { pin_context={true,x.selection} }
        pin_name=strings.clone(track.name,context.temp_allocator)
        pin_offset=v.trace.steps[track.first].source.offset
    }
    if !v.initialized {
        heap:=runtime.default_context().allocator
        mem.dynamic_arena_init(&v.arena,heap,heap); v.choices=make(map[int]bool,heap); v.arms=make(map[int]int,heap); v.initialized=true
    } else { mem.dynamic_arena_free_all(&v.arena) }
    context.allocator=mem.dynamic_arena_allocator(&v.arena)
    v.expanded=make(map[int]bool)
    if projected {
        lookup:^e.Memory_Evidence_Index; focus:^e.Memory_Evidence; selected:e.Memory_Evidence
        if entry!=nil && a.catalog!=nil && a.catalog.root!="" && review.ready {
            if review.lookup.index==nil {
                allocator:=context.allocator
                context.allocator=mem.dynamic_arena_allocator(&review.index_arena)
                review.lookup=e.memory_evidence_index(&review.index,&review.overview)
                context.allocator=allocator
            }
            lookup=&review.lookup
            if choice.valid { selected=memory_selected_path(review,choice); focus=&selected }
        }
        v.trace=e.memory_trace(g,entry,v.choices,a.catalog,lookup=lookup,focus=focus,arms=v.arms)
        if lookup!=nil && (!entry.project_source || !entry.active || entry.test_file && !a.include_tests) {
            v.trace.message="Project lifecycle evidence excludes this procedure under the current file selection."
        }
    } else { v.trace=e.authored_memory_trace(&a.project,g,a.root,v.choices,v.arms,a.catalog) }
    v.valid=true; v.last_node=0; v.path_step= -1
    v.pin=0
    if pin_offset>=0 {
        for track,i in v.trace.tracks {
            if x:=track.instance; x!=nil && (!pin_context.valid || pin_context.selection!=x.selection) || x==nil && pin_context.valid { continue }
            if i>0 && track.name==pin_name && v.trace.steps[track.first].source.offset==pin_offset { v.pin=i; break } }
    }
    for t,i in v.trace.tracks { if t.instance!=nil && t.instance.focused { v.track=i; break } }
    v.cursor=clamp(v.cursor,0,max(0,len(v.trace.steps)-1))
    v.track=clamp(v.track,0,max(0,len(v.trace.tracks)-1))
    if v.track==0 && len(v.trace.tracks)>1 {
        v.track=1
        for item,i in v.trace.tracks { if i>0 && !item.incoming { v.track=i; break } }
    }
}
memory_node_step :: proc(t:^e.Memory_Trace,n:^e.Node,visit:= -1) -> (int,bool) {
    if n==nil { return 0,false }
    if i,ok:=t.by_visit[{n.id,visit}]; ok { return i,true }
    if i,ok:=t.by_node[n.id]; ok { return i,true }
    if n.source.file!="" {
        best:= -1; width:=max(int)
        for s,i in t.steps {
            size:=s.source.end_offset-s.source.offset
            if i>0 && s.node!=0 && s.source.offset<=n.source.offset && s.source.end_offset>=n.source.end_offset && size<width {
                best=i; width=size
            }
        }
        if best>=0 { return best,true }
    }
    return 0,false
}
memory_same_lane_binding :: proc(t:^e.Memory_Trace,reference,track:int) -> bool {
    if reference==track { return true }
    for member in t.tracks[reference].family { if member==track { return true } }
    return false
}
memory_ref_at :: proc(t:^e.Memory_Trace,name:string,at:int,address:=false) -> int {
    storage:=0
    for i:=len(t.refs)-1;i>=0;i-=1 {
        ref:=t.refs[i]
        if ref.name!=name || ref.first>at || ref.until>=0 && at>=ref.until { continue }
        if ref.storage_name==address { return ref.track }
        if ref.storage_name && storage==0 { storage=ref.track }
    }
    return storage
}
memory_select_node :: proc(v:^Memory_View,n:^e.Node,visit:= -1) {
    visit:=visit
    if visit<0 && v.cursor>=0 && v.cursor<len(v.trace.steps) { visit=v.trace.steps[v.cursor].iteration }
    at,ok:=memory_node_step(&v.trace,n,visit)
    if ok { v.cursor=at; v.last_drawn_cursor= -1 }
    if n==nil || len(v.trace.steps)==0 { return }
    track:=v.trace.read_visit[{n.id,v.trace.steps[v.cursor].iteration}]
    if track==0 && (n.kind==.Read || n.kind==.Field || e.is_store_node(n) || n.kind==.Declare) {
        track=memory_ref_at(&v.trace,n.name,v.cursor,n.read_address)
        if track==0 && n.kind==.Field { track=memory_ref_at(&v.trace,n.value,v.cursor) }
    }
    if track==0 && ok {
        step:=v.trace.steps[at]; track=step.track
        if track==0 && len(step.uses)==1 { track=step.uses[0] }
    }
    if track==0 && n.kind==.Read && n.callee_id!=0 {
        if decl,found:=v.trace.by_node[n.callee_id]; found { track=memory_ref_at(&v.trace,n.name,decl) }
    }
    if track>0 { v.track=track }
}
memory_prepare :: proc(a:^Editor,g:^e.Graph) {
    if g==nil { return }
    memory_ensure(a,g)
    v:=&a.memory_view
    if !v.valid { return }
    if v.pending_socket {
        v.pending_socket=false
        if n:=e.node_by_id(g,v.socket_node); n!=nil {
            if port:=e.socket_by_id(n,v.socket,v.output); port!=nil { memory_follow_socket(a,g,n,port,v.output); return }
        }
    }
    visit,step:= -1,-1
    if v.choice.valid && a.tabs.active>=0 && a.tabs.active<len(a.tabs.items) {
        tab:=a.tabs.items[a.tabs.active]
        if a.selected==tab.path_node && tab.path.step>=0 {
            path:=memory_selected_path(&a.cleanup_review,v.choice)
            if tab.path.step<len(path.steps) { step=tab.path.step; visit=e.memory_loop_site(&a.cleanup_review.index,path.steps[step].site).parent }
        }
    }
    if a.selected!=v.last_node || v.path_step!=step {
        memory_select_node(v,e.node_by_id(g,a.selected),visit); v.last_node=a.selected; v.path_step=step
    }
}
memory_follow_socket :: proc(a:^Editor,g:^e.Graph,n:^e.Node,port:^e.Socket,output:bool) {
    v:=&a.memory_view; v.enabled=true; v.lifetimes_selected=true
    memory_ensure(a,g)
    if !v.valid {
        v.socket_node=n.id; v.socket=port.id; v.output=output; v.pending_socket=true
        return
    }
    if len(v.trace.steps)==0 { return }
    producer:=n; name:=port.name; producer_socket:=port.id
    if !output {
        if wire:=e.incoming(g,n.id,port.id); wire!=nil {
            producer=e.node_by_id(g,wire.from_node)
            producer_socket=wire.from_socket
            if out:=e.socket_by_id(producer,wire.from_socket,true); out!=nil { name=out.name }
        } else { v.track=0; return }
    }
    if producer==nil { return }
    v.track=0; memory_select_node(v,n); at:=v.cursor
    memory_select_node(v,producer)
    if !output { v.cursor=at }
    #partial switch producer.kind {
    case .Entry: v.track=memory_ref_at(&v.trace,name,v.cursor)
    case .Variable,.Assign,.Declare,.Read:
        v.track=v.trace.read_visit[{producer.id,v.trace.steps[at].iteration}]
        if v.track==0 { v.track=memory_ref_at(&v.trace,producer.name,v.cursor,producer.read_address) }
    case .Field: v.track=memory_ref_at(&v.trace,producer.value,v.cursor)
    case .Call:
        if v.trace.generated {
            index:=0
            for s in producer.outputs { if s.kind==.Value {
                if s.id==producer_socket { v.track=memory_ref_at(&v.trace,fmt.tprintf("vo_%d_%d",producer.id,index),v.cursor); break }
                index+=1
            } }
        } else if at,found:=memory_node_step(&v.trace,producer,v.trace.steps[at].iteration); found {
            result:=0; v.track=0
            for socket in producer.outputs { if socket.kind==.Value {
                if socket.id==producer_socket && result<len(v.trace.steps[at].results) { v.track=v.trace.steps[at].results[result]; break }
                result+=1
            } }
        }
    case: v.track=0
    }
    clear(&a.selection); a.selected=n.id; a.selection[n.id]=true; v.last_node=n.id
    if v.track>0 { if x:=v.trace.tracks[v.track].instance; x!=nil { v.expanded[x.allocator]=true } }
}
memory_follow :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    v:=&a.memory_view; v.enabled=true; v.lifetimes_selected=true
    if v.socket!=0 && v.socket_node==n.id {
        if s:=e.socket_by_id(n,v.socket,v.output); s!=nil { memory_follow_socket(a,g,n,s,v.output); return }
    }
    memory_prepare(a,g); v.track=0; memory_select_node(v,n)
    if v.track>0 { if x:=v.trace.tracks[v.track].instance; x!=nil { v.expanded[x.allocator]=true } }
}
memory_jump :: proc(a:^Editor,at,track:int,reveal_source:=true) {
    v:=&a.memory_view
    if at<0 || at>=len(v.trace.steps) { return }
    v.cursor=at; v.last_drawn_cursor= -1
    if track>0 { v.track=track } else if id:=v.trace.steps[at].track; id>0 { v.track=id }
    if a.view_mode==.Source {
        v.reveal_source=reveal_source
        if v.track>0 && v.track<len(v.trace.tracks) {
            if instance:=v.trace.tracks[v.track].instance; instance!=nil { v.expanded[instance.allocator]=true }
        }
        return
    }
    g:=current_graph(a); node:=e.node_by_id(g,v.trace.steps[at].node)
    if node!=nil {
        clear(&a.selection); a.selected=node.id; a.selection[node.id]=true; a.inspect_id=0
        display:=node
        if parent:=e.folded_store_owner(g,node.id); parent!=0 { display=e.node_by_id(g,parent) }
        if display!=nil && (!canvas_node_visible(a,g,display) || !gfx.overlaps(node_rect(a,g,display),a.canvas)) {
            focus_flow_node(a,node.id)
        }
    } else { clear(&a.selection); a.selected=0 }
    v.last_node=a.selected
}
memory_node_mark :: proc(a:^Editor,n:^e.Node) -> (string,bool) {
    v:=&a.memory_view
    if !v.enabled || !v.valid || !memory_available(a) { return "",false }
    if len(v.trace.steps)==0 { return "",false }
    i,ok:=memory_node_step(&v.trace,n,v.trace.steps[v.cursor].iteration); if !ok { return "",false }
    step:=v.trace.steps[i]
    for id in step.prior_hazards { if id==v.track || id==v.pin { return "Possible use after release on a later iteration",true } }
    for id in step.hazards { if id==v.track || id==v.pin { return "Use after release",true } }
    if track:=v.trace.read_visit[{n.id,step.iteration}]; track>0 {
        if memory_same_lane_binding(&v.trace,track,v.track) || memory_same_lane_binding(&v.trace,track,v.pin) { return "Reference",true }
        return "",false
    }
    if step.track==0 && len(step.uses)==0 && !step.unknown && !step.branch && step.reset_arena=="" { return "",false }
    related:=step.track!=0 && (step.track==v.track || step.track==v.pin)
    for track in step.uses { related=related || track==v.track || track==v.pin }
    return step.unknown ? "Unknown effect" : step.label,related
}
memory_status :: proc(trace:^e.Memory_Trace,id,at:int) -> string {
    t:=trace.tracks[id]
    if at<t.first { return "Storage has not appeared yet" }
    if t.instance!=nil && t.instance.stop==.Search_Limit {
        return "Selected lifecycle · search limited" if t.instance.focused else "Drawer background search limited"
    }
    if t.last>=0 && at>=t.last {
        if t.local { return "Local storage out of scope" }
        if trace.steps[t.last].reset_arena!="" { return fmt.tprintf("Arena reset at step %d",t.last+1) }
        return "Released here" if at==t.last else fmt.tprintf("Released at step %d",t.last+1)
    }
    if t.uncertain>=0 && at>=t.uncertain { return "Lifetime uncertain after this operation" }
    if t.incoming && t.instance==nil { return "Incoming storage of unknown origin" }
    if trace.steps[at].label=="Exit" { return "No end traced on this path" }
    return "Live on this path"
}
memory_inspector :: proc(a:^Editor,g:^e.Graph) {
    ctx:=&a.ui; v:=&a.memory_view; t:=&v.trace
    row(ctx); ui.label(ctx,"MEMORY")
    if len(t.steps)==0 { row(ctx,44); ui.text(ctx,t.message); return }
    s:=t.steps[v.cursor]
    row(ctx); ui.label(ctx,fmt.tprintf("After %d · %s",v.cursor+1,s.label))
    if t.has_branch { row(ctx,42); ui.text(ctx,"Shown branch only. Switch branches to inspect other paths.") }
    if s.iteration_title!="" { row(ctx); ui.label(ctx,s.iteration_title) }
    if s.branch && len(s.arms)>0 {
        for title,i in s.arms {
            row(ctx)
            if button(ctx,fmt.tprintf("%s %s","Selected ·" if i==s.arm else "Choose ·",title)) && i!=s.arm {
                v.arms[s.branch_offset]=i; v.valid=false; v.track=0; return
            }
        }
    } else if s.branch {
        row(ctx); if button(ctx,s.take_then ? "Path: True   /   switch to False" : "Path: False   /   switch to True") {
            v.choices[s.branch_offset]=!s.take_then; v.valid=false; v.track=0; return
        }
    }
    if s.unknown { row(ctx,42); ui.text(ctx,"Memory effects at this statement are unknown.") }
    if v.track>0 && v.track<len(t.tracks) {
        track:=t.tracks[v.track]
        for id in s.hazards {
            if id!=v.track { continue }
            text:="Overview warning · use after release on this path"
            for prior in s.prior_hazards { if prior==id { text="Possible use after release on a later iteration"; break } }
            row(ctx); ui.text(ctx,text)
        }
        row(ctx); ui.label(ctx,track.name); row(ctx); ui.text(ctx,memory_status(t,v.track,v.cursor))
        row(ctx); ui.text(ctx,fmt.tprintf("Origin · %s",track.origin))
        if x:=track.instance; x!=nil {
            row(ctx); ui.text(ctx,fmt.tprintf("Allocator · %s",x.storage if x.storage!="" else "Unknown"))
            if x.caller!="" { row(ctx); ui.text(ctx,fmt.tprintf("Caller · %s",x.caller)) }
            if memory_partial_outcome(&a.cleanup_review,x.allocation,x.selection.outcome) { row(ctx); ui.label(ctx,"Incomplete analysis") }
            row(ctx); ui.text(ctx,fmt.tprintf("Overview outcome · %s",memory_fate_title(x.fate)))
            reason:=x.stop_reason if x.stop_reason!="" else memory_path_end(x.stop)
            if reason!="" {
                label:="Selected lifecycle" if x.focused else "Drawer background trace"
                row(ctx); ui.label(ctx,label)
                if x.endpoint.source.file!="" {
                    row(ctx); if button(ctx,fmt.tprintf("Last supported step · %s",memory_endpoint_location(x.endpoint))) { request_memory_site(a,x.endpoint,.Source,false) }
                }
                row(ctx,48); ui.text(ctx,reason)
            }
        }
        row(ctx); ui.label(ctx,"Known references after this step")
        found:=false
        for ref in t.refs { if memory_same_lane_binding(t,ref.track,v.track) && ref.first<=v.cursor && (ref.until<0 || v.cursor<ref.until) {
            row(ctx,20); ui.text(ctx,ref.name); found=true
        } }
        if !found { row(ctx); ui.label(ctx,"None traced") }
        row(ctx); if button(ctx,v.pin==v.track ? "Unpin lifetime" : "Pin lifetime for comparison") { v.pin=v.pin==v.track ? 0 : v.track }
        columns(ctx,2)
        if button(ctx,"First step") { memory_jump(a,track.first,v.track) }
        if ui.action_button(ctx,"End of lifetime",track.last>=0) { memory_jump(a,track.last,v.track) }
    } else { row(ctx); ui.text(ctx,"Choose a storage row to inspect its references.") }
    if g==nil { return }
    row(ctx); _=ui.checkbox(ctx,"Events on nodes",&v.labels)
    row(ctx); ui.label(ctx,t.generated ? "GENERATED SOURCE" : "SOURCE")
    row(ctx,30); ui.text(ctx,short_text(s.excerpt,400))
    if s.source.file!="" {
        source_location_preview(a,s.source)
        if !t.generated {
            label:="Open memory step in Source" if a.memory_investigation_view==.Source else "Open memory step in Visual Code"
            row(ctx)
            if button(ctx,label) {
                entry:=visual_code_entry_identity(a,a.body_entry_key,a.body_source)
                a.tabs.request={kind=.MemorySite,definition={source=s.source},memory_entry=entry}
            }
        }
    }
    if a.selected!=0 {
        node:=e.node_by_id(g,a.selected)
        if _,on_path:=memory_node_step(t,node); !on_path && node!=nil && node.source.file!="" {
            row(ctx,44); ui.text(ctx,"No step for this node on the selected path.")
        }
    }
}
