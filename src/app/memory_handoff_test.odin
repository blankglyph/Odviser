package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

handoff_expect :: proc(t:^testing.T,r:^e.Handoff_Route,stage:e.Handoff_Stage,kind:e.Handoff_Kind,fragment:string) {
    for row in r.transitions {
        if row.stage==stage && row.kind==kind && strings.contains(row.site.text,fragment) && row.site.source.line>0 { return }
    }
    testing.expectf(t,false,"Missing %v / %v / %s on %s",stage,kind,fragment,r.channel)
}
handoff_find_route :: proc(t:^testing.T,idx:^e.Cleanup_Index,channel:string)->^e.Handoff_Route {
    for &route in idx.handoffs { if route.channel==channel { return &route } }
    testing.expectf(t,false,"Missing channel %s",channel); return nil
}
@test
memory_handoff_distinguishes_named_channels_and_payload_storage :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_handoff"); defer path_test_close(a)
    idx:=&a.cleanup_review.index
    r:=handoff_find_route(t,idx,"Dock.ready"); if r==nil { return }
    handoff_expect(t,r,.Prepare,.Copy,"strings.clone(input.content)")
    handoff_expect(t,r,.Prepare,.Move,"crate.content = input.content")
    handoff_expect(t,r,.Prepare,.Borrow,"context.temp_allocator")
    handoff_expect(t,r,.Prepare,.Borrow,`strings.clone("staging", temporary)`)
    handoff_expect(t,r,.Prepare,.Copy,"strings.clone(buffer)")
    handoff_expect(t,r,.Sent,.Send,"wire.try_send(port.ready, outgoing)")
    handoff_expect(t,r,.Failed,.Release,"retire(&leftover)")
    handoff_expect(t,r,.Received,.Return,"return box, true")
    handoff_expect(t,r,.Received,.Store,"seat.kept = words")
    handoff_expect(t,r,.Prepare,.Worker,"bake(port, &job")
    testing.expect(t,len(r.related)==1 && idx.handoffs[r.related[0]].channel=="Dock.intake")
    handoff_expect(t,r,.Discard,.Release,"retire(&box)")
    handoff_expect(t,r,.Shutdown,.Release,"retire(&remainder)")
    handoff_expect(t,r,.Shutdown,.Destroy,"wire.destroy(&port.ready)")
    spare:=handoff_find_route(t,idx,"Dock.spare"); if spare==nil { return }
    handoff_expect(t,spare,.Failed,.Unresolved,"try_send(port.spare")
    handoff_expect(t,spare,.Received,.Unresolved,"try_send(port.spare")
    handoff_expect(t,spare,.Failed,.Release,"retire(&spare_copy)")
    conditional:=false
    for row in spare.transitions {
        testing.expect(t,row.kind!=.Receive && row.kind!=.Copy)
        if row.kind==.Unresolved && strings.contains(row.detail,"further condition") { conditional=true }
    }
    testing.expect(t,conditional)
    disputed:=handoff_find_route(t,idx,"Dock.disputed"); if disputed==nil { return }
    handoff_expect(t,disputed,.Sent,.Unresolved,"retire(&sender_alias)")
    handoff_expect(t,disputed,.Failed,.Unresolved,"try_send(port.disputed")
    handoff_expect(t,disputed,.Received,.Unresolved,"try_recv(port.disputed")
    for row in disputed.transitions { testing.expect(t,row.kind!=.Release) }
}

@test
memory_handoff_graph_opens_transition_and_supporting_source :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    project:=report_test_workspace(t)
    copy_test_project("tests/fixtures/memory_handoff",project)
    a:=path_test_editor(project,ready=false); defer path_test_close(a)
    a.local_root=e.absolute_path("."); a.explore_only=true
    await_memory_review(a)
    dismiss_cleanup_review(&a.cleanup_review); await_memory_review(a)
    testing.expect(t,a.cleanup_review.cache_hit)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    graph :: proc(a:^Editor) { memory_handoff_panel(a,{0,0,1500,850}) }
    detail :: proc(a:^Editor) { memory_handoff_details(a,{0,0,1500,900}) }
    path_test_click(t,a,path_test_overview,"Handoffs",true)
    v:=&a.cleanup_review
    testing.expect_value(t,v.page,Memory_Page.Handoffs)
    path_test_click(t,a,graph,"Choose channel")
    path_test_click(t,a,graph,"Dock.ready",true)
    path_test_click(t,a,graph,"Send failed",true)
    testing.expect_value(t,v.handoff_stage,e.Handoff_Stage.Failed)
    path_test_click(t,a,detail,"retire(&leftover)")
    ui.begin(&a.ui); path_test_inspector(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Supporting statement") && map_test_text(a,"delete(box.content)",false))
    path_test_click(t,a,path_test_inspector,"Open source",true)
    testing.expect(t,a.view_mode==.Source)
    testing.expect(t,strings.has_suffix(a.source_view_content.file,"post.odin"))
}
