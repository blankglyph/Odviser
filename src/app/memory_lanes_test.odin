package main

import "core:mem"
import "core:testing"
import "core:strings"
import e "../engine"

@test
memory_drawer_follows_socket_selected_during_indexing :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_lanes",ready=false); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    a.view_mode=.VisualCode
    for &entry in a.catalog.entries { if entry.name=="choose_storage" { open_body(a,&entry); break } }
    for &node in a.view.nodes {
        if node.kind!=.Call || node.name!="new" { continue }
        for &port in node.outputs {
            if port.kind!=.Value { continue }
            a.catalog.syntax_pending=true
            memory_follow_socket(a,&a.view,&node,&port,true)
            v:=&a.memory_view
            testing.expect(t,v.enabled && v.lifetimes_selected && v.pending_socket && !v.valid && len(v.trace.steps)==0)
            a.catalog.syntax_pending=false
            await_memory_review(a)
            memory_prepare(a,&a.view)
            testing.expectf(t,v.valid && !v.pending_socket && a.selected==node.id && v.track>0,
                "valid=%v pending=%v selected=%d expected=%d track=%d step=%d steps=%d",v.valid,v.pending_socket,a.selected,node.id,v.track,v.cursor,len(v.trace.steps))
            if v.track>0 { testing.expect(t,v.trace.tracks[v.track].instance!=nil) }
            return
        }
    }
    testing.expect(t,false,"Missing allocation output socket")
}

@test
memory_drawer_continues_past_loop_and_switch :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_lanes"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"lanes.after_control")
    path_test_click(t,a,path_test_details,"p",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"after_control","new(int)",.Allocation)
    memory_prepare(a,current_graph(a))
    v:=&a.memory_view
    allocate:=memory_test_step(t,&v.trace,"Allocate")
    release:=memory_test_step(t,&v.trace,"Release")
    later:= -1
    for step,i in v.trace.steps { if step.excerpt=="later := p^" { later=i } }
    testing.expect(t,allocate<release && release<later,"The release and the later read must appear in execution order")
    if later<0 { return }
    id:=v.trace.steps[allocate].track
    testing.expect(t,id>0 && v.trace.tracks[id].last==release)
    used:=false
    for use in v.trace.steps[later].uses { used=used || use==id }
    testing.expect(t,len(v.trace.steps[later].hazards)==1 && v.trace.steps[later].hazards[0]==id)
    testing.expect(t,used && memory_ref_at(&v.trace,"later",later)==0)
    testing.expect(t,strings.contains(v.trace.message,"Later iterations"))
    dispatch:=memory_test_step(t,&v.trace,"Switch")
    v.enabled=true; memory_jump(a,dispatch,0)
    path_test_click(t,a,path_test_graph,"Choose · 2",true)
    memory_prepare(a,&a.view)
    allocate=memory_test_step(t,&v.trace,"Allocate")
    id=v.trace.steps[allocate].track
    testing.expect(t,v.trace.tracks[id].last<0 && v.trace.steps[dispatch].arm==1)
    for step in v.trace.steps { testing.expect(t,step.excerpt!="free(p)" && len(step.hazards)==0) }
    memory_jump(a,dispatch,0); path_test_click(t,a,path_test_graph,"Choose · 1",true); memory_prepare(a,&a.view)
    release=memory_test_step(t,&v.trace,"Release")
    node:=e.node_by_id(&a.view,v.trace.steps[release].node)
    if !testing.expect(t,node!=nil) { return }
    socket:=false
    for &port in node.inputs { if port.kind==.Value {
        memory_follow_socket(a,&a.view,node,&port,false); socket=true; break
    } }
    testing.expect(t,socket && v.track==v.trace.steps[allocate].track && v.cursor==release)
    selected:=v.trace.tracks[v.track].instance
    if !testing.expect(t,selected!=nil) { return }
    overview:=&a.cleanup_review
    shared:=memory_selected_path(overview,a.tabs.items[a.tabs.active].path.choice)
    testing.expect(t,selected.focused && shared.allocation==selected.allocation)
    testing.expect_value(t,shared.allocator,selected.allocator)
    testing.expect_value(t,shared.fate,selected.fate)
}

lane_test_open :: proc(t:^testing.T,a:^Editor,name:string) -> ^e.Memory_Trace {
    for &entry in a.catalog.entries { if entry.name==name && entry.body!=nil {
        a.view_mode=.VisualCode; open_body(a,&entry); memory_prepare(a,&a.view)
        return &a.memory_view.trace
    } }
    testing.expectf(t,false,"Missing procedure %s",name); return nil
}
lane_test_track :: proc(t:^testing.T,trace:^e.Memory_Trace,name:string) -> ^e.Memory_Track {
    for &track in trace.tracks { if track.name==name && track.instance!=nil { return &track } }
    testing.expectf(t,false,"Missing indexed lane %s",name); return nil
}
@test
memory_drawer_keeps_selected_overview_call_and_allocator :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers")
    for name in ([2]string{"freed","leaked"}) {
        path_test_click(t,a,path_test_details,e.cat(name,"   ·"))
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"two_callers","remember()",.Result)
        link:=a.tabs.items[a.tabs.active].path
        path:=memory_selected_path(&a.cleanup_review,link.choice)
        memory_prepare(a,current_graph(a))
        v:=&a.memory_view
        if !testing.expect(t,v.track>0) { return }
        track:=v.trace.tracks[v.track]; item:=track.instance
        if !testing.expect(t,item!=nil) { return }
        testing.expect(t,item.focused && item.call==path.call && item.allocator==path.allocator && item.fate==path.fate)
        testing.expect_value(t,track.name,name)
        testing.expect(t,(name=="freed" && track.last>0 && v.trace.steps[track.last].excerpt=="delete(freed)") || (name=="leaked" && track.last<0))
        path_test_click(t,a,path_test_graph,"Previous step")
        path_test_click(t,a,path_test_graph,"Previous step")
        path_test_step(t,a,"remember",`strings.clone("result")`,.Allocation)
        memory_prepare(a,current_graph(a))
        track=v.trace.tracks[v.track]; item=track.instance
        testing.expect(t,item!=nil && item.focused && item.call==path.call && item.fate==path.fate)
        path_test_click(t,a,path_test_graph,"Return to overview")
    }
    trace:=lane_test_open(t,a,"two_allocators")
    scratch:=lane_test_track(t,trace,"scratch"); heap:=lane_test_track(t,trace,"heap")
    if scratch!=nil && heap!=nil {
        testing.expect(t,scratch.instance.allocation==heap.instance.allocation && scratch.instance.allocator!=heap.instance.allocator)
        testing.expect(t,scratch.instance.fate==.Temp && heap.instance.fate!=.Temp && heap.arena=="")
    }
    trace=lane_test_open(t,a,"use_pair")
    testing.expect(t,memory_ref_at(trace,"first",memory_test_step(t,trace,"Store owned"))==0)
    track:=lane_test_track(t,trace,"owned")
    if track!=nil { testing.expect(t,track.last>=0 && trace.steps[track.last].excerpt=="delete(owned)") }
}
@test
memory_drawer_uses_destroy_callback_and_region_evidence :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_evidence"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    trace:=lane_test_open(t,a,"store_and_release")
    child:=lane_test_track(t,trace,"owner.child")
    if child!=nil { testing.expect(t,child.last>=0 && trace.steps[child.last].excerpt=="dispose(owner.child)") }
    trace=lane_test_open(t,a,"register")
    data:=lane_test_track(t,trace,"p")
    if data!=nil {
        testing.expect(t,data.last<0 && data.uncertain==memory_test_step(t,trace,"Callback transfer"))
        testing.expect(t,data.instance.fate==.Released)
    }
    trace=lane_test_open(t,a,"deliver")
    input:=lane_test_track(t,trace,"userdata")
    if input!=nil { testing.expect(t,input.incoming && input.last>=0 && trace.steps[input.last].excerpt=="free(userdata)") }
    b:=path_test_editor("tests/fixtures/memory_regions"); defer path_test_close(b)
    defer destroy_memory_view(&b.memory_view)
    trace=lane_test_open(t,b,"end_regions")
    keep:=lane_test_track(t,trace,"keep"); scratch:=lane_test_track(t,trace,"scratch")
    if keep!=nil && scratch!=nil {
        testing.expect(t,keep.instance.allocator==scratch.instance.allocator && keep.last>scratch.last && scratch.last>0)
        if scratch.last>=0 && keep.last>=0 {
            testing.expect_value(t,trace.steps[scratch.last].excerpt,"virtual.arena_temp_end(mark)")
            testing.expect_value(t,trace.steps[keep.last].excerpt,"virtual.arena_free_all(a)")
        }
    }
    trace=lane_test_open(t,b,"guard_then_defer")
    inside:=lane_test_track(t,trace,"inside")
    if inside!=nil && testing.expect(t,inside.last>0) {
        testing.expect_value(t,trace.steps[inside.last].excerpt,"runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()")
        testing.expect(t,inside.first<inside.last)
    }
}

@test
memory_authored_caller_tracks_generated_helper_result :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); producer:=e.create_graph(&p,"copy_text",".","main"); caller:=e.create_graph(&p,"consume_text",".","main")
    g:=e.graph_by_id(&p,producer)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="text",type_name="string"})
    append(&g.results,e.Parameter{id=e.new_id(&p),name="result",type_name="string"})
    e.sync_signature(&p,producer)
    start:=e.scope_by_id(g,g.root_scope).entry
    clone:=e.create_call(&p,g,g.root_scope,{},0,"clone",g.params[:],g.results[:],"core:strings","strings")
    ret:=e.create_node(&p,g,.Return,g.root_scope,{})
    testing.expect_value(t,e.connect_value(&p,g,start,0,clone,0),"")
    testing.expect_value(t,e.connect_value(&p,g,clone,0,ret,0),"")
    testing.expect_value(t,e.connect_exec(&p,g,start,clone),"")
    testing.expect_value(t,e.connect_exec(&p,g,clone,ret),"")
    owner:=e.graph_by_id(&p,caller)
    append(&owner.params,e.Parameter{id=e.new_id(&p),name="original",type_name="string"})
    e.sync_signature(&p,caller)
    entry:=e.scope_by_id(owner,owner.root_scope).entry
    call:=e.create_call(&p,owner,owner.root_scope,{},producer,g.name,g.params[:],g.results[:])
    release:=e.create_call(&p,owner,owner.root_scope,{},0,"delete",g.params[:],nil)
    testing.expect_value(t,e.connect_value(&p,owner,entry,0,call,0),"")
    testing.expect_value(t,e.connect_value(&p,owner,call,0,release,0),"")
    testing.expect_value(t,e.connect_exec(&p,owner,entry,call),"")
    testing.expect_value(t,e.connect_exec(&p,owner,call,release),"")
    trace:=e.authored_memory_trace(&p,owner,".",nil)
    if !testing.expectf(t,trace.generated && len(trace.steps)>0,"Generated source: %s",trace.message) { return }
    receive:=memory_test_step(t,&trace,"Call result"); end:=memory_test_step(t,&trace,"Release")
    track:=trace.tracks[trace.steps[receive].track]
    testing.expect(t,track.instance!=nil && track.instance.fate==.Released && track.last==end)
    testing.expect(t,trace.steps[receive].node==call && trace.steps[end].node==release)
}

@test
memory_drawer_callee_releases_the_selected_value :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_lanes"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    trace:=lane_test_open(t,a,"choose_storage")
    branch:=memory_test_step(t,trace,"Branch")
    for selected in ([2]bool{true,false}) {
        a.memory_view.choices[trace.steps[branch].branch_offset]=selected; a.memory_view.valid=false
        memory_prepare(a,current_graph(a))
        first:=lane_test_track(t,trace,"first"); second:=lane_test_track(t,trace,"second")
        if first==nil || second==nil { return }
        testing.expect_value(t,second.last>=0,selected)
        testing.expect_value(t,first.last>=0,!selected)
    }
    trace=lane_test_open(t,a,"descriptor_caller")
    buffer:=lane_test_track(t,trace,"buffer")
    if buffer==nil { return }
    if testing.expect(t,buffer.last>=0) { testing.expect_value(t,trace.steps[buffer.last].excerpt,"clear_buffer(descriptor)") }
    cell:=memory_ref_at(trace,"descriptor",memory_test_step(t,trace,"Store descriptor"))
    testing.expect(t,cell>0 && trace.tracks[cell].local && trace.tracks[cell].last>buffer.last)
}

@test
memory_drawer_loop_instances :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_loops"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    for name in ([8]string{"last_only","balanced","reset_each","leak_each","next_use","carry","exit_order","return_order"}) {
        trace:=lane_test_open(t,a,name)
        count,stale:=0,0
        for step in trace.steps { stale+=len(step.hazards) }
        for track in trace.tracks {
            if track.instance==nil || track.incoming { continue }
            count+=1
            if track.name=="unreachable" { testing.expect(t,false,"The graph followed an exited loop path") }
            want_end:=name!="leak_each" && (name!="last_only" || count==3)
            testing.expectf(t,(track.last>=0)==want_end,"%s %s instance %d ends at %d",name,track.name,count,track.last)
            if name=="reset_each" && track.last>=0 {
                testing.expect(t,trace.steps[track.first].iteration==trace.steps[track.last].iteration && trace.steps[track.last].label=="Arena reset")
            }
        }
        testing.expectf(t,count==(1 if name=="next_use" || name=="carry" else 3),"%s got %d tracks",name,count)
        testing.expectf(t,stale==int(name=="next_use"),"%s got %d stale accesses",name,stale)
    }
    late:=lane_test_open(t,a,"late_stale")
    wrapped:=false
    for s in late.steps { if len(s.prior_hazards)>0 { wrapped=true; testing.expect_value(t,s.iteration_title,"iteration 3+") } }
    testing.expect(t,wrapped)
    trace:=lane_test_open(t,a,"unknown_count")
    loop:=memory_test_step(t,trace,"Loop")
    testing.expect(t,len(trace.steps[loop].arms)==4 && trace.steps[loop].arms[0]=="Skip loop" && trace.steps[loop].arms[3]=="3 or more iterations")
    for choice in ([3]int{0,1,2}) {
        a.memory_view.arms[trace.steps[loop].branch_offset]=choice; a.memory_view.valid=false; memory_prepare(a,&a.view)
        stale:=false; visits:=0
        for step in trace.steps { if step.label=="Iteration" { visits+=1 }; stale=stale || len(step.hazards)>0 }
        testing.expect(t,visits==choice && stale==(choice==2))
    }
}

@test
memory_drawer_reopens_the_selected_iteration :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_loops"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"loops.last_only")
    for visit,i in ([3]string{"iteration 2","iteration 1","iteration 3"}) {
        path_test_click(t,a,path_test_details,visit)
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"last_only","new(int)",.Allocation)
        memory_prepare(a,current_graph(a))
        v:=&a.memory_view
        if !testing.expect(t,v.track>0 && v.trace.tracks[v.track].instance!=nil) { return }
        track:=v.trace.tracks[v.track]
        testing.expect(t,track.instance.focused && v.trace.steps[track.first].iteration_title==visit)
        testing.expect(t,v.trace.steps[v.cursor].iteration_title==visit && (track.last>=0)==(i==2))
        node:=e.node_by_id(current_graph(a),a.selected)
        for &port in node.outputs { if port.kind==.Value {
            memory_follow_socket(a,current_graph(a),node,&port,true)
            testing.expect(t,v.track>0 && v.trace.steps[v.trace.tracks[v.track].first].iteration_title==visit)
            break
        } }
        path_test_click(t,a,path_test_graph,"Return to overview")
    }
}
