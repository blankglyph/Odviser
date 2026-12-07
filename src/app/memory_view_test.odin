package main

import "core:mem"
import "core:strings"
import "core:testing"
import ast "core:odin/ast"
import e "../engine"
import ui "../ui"

memory_test_body :: proc(t:^testing.T,source,name:string) -> (entry:e.Catalog_Entry,g:e.Graph) {
    file,err:=e.parse_source_file("memory_fixture.odin",source)
    testing.expectf(t,err=="","Parse fixture: %s",err)
    if err!="" { return }
    for decl in file.decls {
        value,ok:=decl.derived.(^ast.Value_Decl)
        if !ok || len(value.names)!=1 || e.name_of(value.names[0])!=name { continue }
        lit:=value.values[0].derived.(^ast.Proc_Lit)
        entry=e.Catalog_Entry{key=name,name=name,kind=.Procedure,file=file,body=lit.body,
            active=true,source=e.location(decl),params=e.signature_params(file,lit.type.params),results=e.signature_params(file,lit.type.results)}
        g=e.body_projection(&entry)
        return
    }
    testing.expectf(t,false,"Missing procedure %s",name); return
}
memory_test_step :: proc(t:^testing.T,trace:^e.Memory_Trace,label:string) -> int {
    for s,i in trace.steps { if s.label==label { return i } }
    testing.expectf(t,false,"Missing memory step %s",label); return 0
}

@test
memory_replacement_tracks_overlapping_storage_and_rebinding :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    src:=`package fixture
import f "core:fmt"
Editor :: struct { owned, status:string }
replace :: proc(a:^Editor) {
    next := f.aprintf("new")
    delete(a.owned); a.owned=next; a.status=next
}
`
    entry,g:=memory_test_body(t,src,"replace"); trace:=e.memory_trace(&g,&entry,nil)
    allocate:=memory_test_step(t,&trace,"Allocate"); release:=memory_test_step(t,&trace,"Release"); exit:=len(trace.steps)-1
    old,newer:=trace.steps[release].track,trace.steps[allocate].track
    testing.expect(t,old!=newer && allocate<release && trace.tracks[old].first<allocate && trace.tracks[old].last==release)
    testing.expect(t,trace.steps[release].excerpt=="delete(a.owned)" && trace.steps[release].node!=0)
    testing.expect(t,memory_ref_at(&trace,"a.owned",release)==old && memory_ref_at(&trace,"a.status",release)==0)
    testing.expect(t,memory_ref_at(&trace,"next",exit)==0 && memory_ref_at(&trace,"a.owned",exit)==newer && memory_ref_at(&trace,"a.status",exit)==newer)
    testing.expect(t,trace.steps[exit].excerpt=="}" && trace.tracks[newer].last== -1)
}

@test
memory_branch_defer_arena_and_early_return :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:=`package fixture
import m "core:mem"
work :: proc(early:bool) {
    pool:m.Dynamic_Arena
    heap:=m.dynamic_arena_allocator(&pool)
    one:=make([]u8,4,heap)
    two:=make([]u8,8,heap)
    if early {
        defer m.dynamic_arena_free_all(&pool)
        return
    }
    delete(one)
    opaque(two)
}
`
    entry,g:=memory_test_body(t,source,"work"); choices:=make(map[int]bool)
    trace:=e.memory_trace(&g,&entry,choices)
    branch:=memory_test_step(t,&trace,"Branch"); schedule:=memory_test_step(t,&trace,"Schedule defer"); reset:=memory_test_step(t,&trace,"Arena reset")
    registration:=e.node_by_id(&g,trace.steps[schedule].node)
    cleanup:=e.node_by_id(&g,trace.steps[reset].node)
    testing.expect(t,schedule<reset && registration!=nil && registration.kind==.Defer)
    testing.expect(t,cleanup!=nil && cleanup.kind==.Call && registration!=nil && cleanup.scope==registration.body_scope)
    found:=0
    for item in trace.tracks { if item.arena!="" { found+=1; testing.expect(t,item.last==reset) } }
    testing.expect(t,found==2)
    choices[trace.steps[branch].branch_offset]=false
    other:=e.memory_trace(&g,&entry,choices)
    for s in other.steps { testing.expect(t,s.label!="Arena reset" && s.label!="Schedule defer") }
    release:=memory_test_step(t,&other,"Ineffective release")
    for item in other.tracks {
        if item.name=="one" { testing.expect(t,item.last<0 && item.instance!=nil && item.instance.fate==.Arena) }
        if item.name=="two" { testing.expect(t,item.last<0 && item.uncertain>release) }
    }
}

@test
memory_authored_graph_uses_execution_order_and_generated_source_map :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"identity",".","main"); g:=e.graph_by_id(&p,gid)
    append(&g.params,e.Parameter{id=e.new_id(&p),name="message",type_name="string"})
    append(&g.results,e.Parameter{id=e.new_id(&p),name="result",type_name="string"}); e.sync_signature(&p,gid)
    entry:=e.scope_by_id(g,g.root_scope).entry
    ret:=e.create_node(&p,g,.Return,g.root_scope,{-900,300})
    testing.expect(t,e.connect_value(&p,g,entry,0,ret,0)=="")
    testing.expect(t,e.connect_exec(&p,g,entry,ret)=="")
    trace:=e.authored_memory_trace(&p,g,".",nil)
    testing.expectf(t,trace.generated && trace.message=="","Authored trace: %s",trace.message)
    if !trace.generated { return }
    at:=memory_test_step(t,&trace,"Return")
    testing.expect(t,trace.steps[at].node==ret && trace.steps[at].excerpt=="return message" && at==trace.by_node[ret])
    testing.expect(t,memory_ref_at(&trace,"Return value 1",at)==memory_ref_at(&trace,"message",0))
}

@test
memory_deferred_release_uses_final_binding_and_keeps_unknown_effects_explicit :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:=`package fixture
work :: proc() {
    p:=new(int)
    q:=new(int)
    defer free(p)
    p,q=q,p
    { p:=new(int); free(p) }
    unknown(&q)
}
`
    entry,g:=memory_test_body(t,source,"work"); trace:=e.memory_trace(&g,&entry,nil)
    original:=memory_ref_at(&trace,"p",memory_test_step(t,&trace,"Store p"))
    later:=memory_ref_at(&trace,"q",memory_test_step(t,&trace,"Store q"))
    testing.expect(t,original>0 && later>0 && original!=later)
    if original==0 || later==0 { return }
    testing.expect(t,trace.tracks[original].last<0 && trace.tracks[original].uncertain>=0)
    ended:=trace.tracks[later].last; testing.expect(t,ended>0 && trace.steps[ended].excerpt=="free(p)")
    for s,i in trace.steps {
        if s.label=="unknown" { testing.expect(t,s.unknown && memory_ref_at(&trace,"q",i,true)!=0) }
    }
}

expect_inline_memory_controls :: proc(t:^testing.T,a:^Editor,neighbor:string) {
    position :: proc(a:^Editor,label:string) -> ui.Vec2 {
        for cmd in a.ui.commands {
            if text,ok:=cmd.variant.(ui.Command_Text); ok && text.str==label { return text.pos }
        }
        return {-1,-1}
    }
    before:=position(a,neighbor)
    title:=position(a,"Memory mode")
    exit:=position(a,"Exit memory")
    testing.expect(t,before.x>=0 && before.x<exit.x && exit.x<title.x && before.y==title.y && title.y==exit.y)
    testing.expect(t,graph_header_extra_height(a,a.graph_workspace.width)==0)
}

@test
memory_drawer_click_and_follow_keep_canvas_and_selection_in_sync :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    entry,g:=memory_test_body(t,"package fixture\nwork :: proc(){ p:=new(int); delete(p) }\n","work")
    a:=new(Editor); a.view=g; a.viewing=true; a.view_key="body:test"; a.body_entry_key=entry.key; a.body_source=entry.source
    a.scope=g.root_scope; a.catalog=new(e.Catalog); append(&a.catalog.entries,entry); a.selection=make(map[e.Id]bool)
    a.canvas={0,0,1200,650}; a.view.pan={20,45}; a.view.zoom=1; a.memory_view.enabled=true
    defer destroy_memory_view(&a.memory_view)
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    memory_prepare(a,&a.view)
    release:=memory_test_step(t,&a.memory_view.trace,"Release")
    a.view_mode=.VisualCode; a.memory_view.lifetimes_selected=true; a.bottom_height=200
    a.graph_workspace=a.canvas
    target:ui.Vec2
    for frame in 0..<2 {
        if frame==1 { ui.input_mouse_down(&a.ui,target.x,target.y,.LEFT); ui.input_mouse_up(&a.ui,target.x,target.y,.LEFT) }
        ui.begin(&a.ui); graph_header(a); bottom_panel(a,1200,874); ui.end(&a.ui)
        for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && strings.contains(text.str,"Release") { target={text.pos[0]+4,text.pos[1]+4} } }
    }
    testing.expect(t,target.x>0 && a.memory_view.cursor==release && a.selected==a.memory_view.trace.steps[release].node)
    node:=e.node_by_id(&a.view,a.selected); if node==nil { return }
    pan:=a.view.pan
    for command in a.ui.commands {
        if text,ok:=command.variant.(ui.Command_Text); ok && text.str=="Output" {
            ui.input_mouse_down(&a.ui,text.pos.x+2,text.pos.y+2,.LEFT)
            ui.input_mouse_up(&a.ui,text.pos.x+2,text.pos.y+2,.LEFT)
            break
        }
    }
    ui.begin(&a.ui); graph_header(a); bottom_panel(a,1200,874); ui.end(&a.ui)
    testing.expect(t,a.source_tab==2 && !a.memory_view.lifetimes_selected && a.memory_view.cursor==release)
    expect_inline_memory_controls(t,a,"Variables")
    testing.expect(t,!source_link_smoke_text(a,"Memory"))
    for command in a.ui.commands {
        if text,ok:=command.variant.(ui.Command_Text); ok && text.str=="Exit memory" {
            ui.input_mouse_down(&a.ui,text.pos.x+2,text.pos.y+2,.LEFT)
            ui.input_mouse_up(&a.ui,text.pos.x+2,text.pos.y+2,.LEFT)
            break
        }
    }
    ui.begin(&a.ui); graph_header(a); bottom_panel(a,1200,874); ui.end(&a.ui)
    testing.expect(t,!a.memory_view.enabled && a.selected==node.id && source_link_smoke_text(a,"Process output"))
    memory_follow(a,&a.view,node)
    ui.begin(&a.ui); graph_header(a); bottom_panel(a,1200,874); ui.end(&a.ui)
    testing.expect(t,source_link_smoke_text(a,"Memory lifetimes") && source_link_smoke_text(a,"Storage"))
    testing.expect(t,a.memory_view.track==a.memory_view.trace.steps[release].track && a.view.pan==pan)
    a.memory_view.pin=a.memory_view.track
    memory_jump(a,len(a.memory_view.trace.steps)-1,0)
    testing.expect(t,a.memory_view.pin!=0 && a.selected==0)
}

@test
memory_lifetimes_scrolls_to_later_steps_without_moving_storage_names_or_selection :: proc(t:^testing.T) {
    frame :: proc(a:^Editor) { ui.begin(&a.ui); bottom_panel(a,a.canvas.width,a.canvas.height+24); ui.end(&a.ui) }
    position :: proc(a:^Editor,label:string) -> ui.Vec2 {
        for cmd in a.ui.commands {
            if text,ok:=cmd.variant.(ui.Command_Text); ok && text.str==label { return text.pos }
        }
        return {-1,-1}
    }
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=new(Editor); a.canvas={0,0,520,170}; a.viewing=true; a.view_mode=.VisualCode; a.selection=make(map[e.Id]bool)
    ctx:=&a.ui; ui.init(ctx,nil,nil); defer ui.destroy(ctx)
    ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; ctx.text_height=proc(_:ui.Font)->i32 { return 16 }
    v:=&a.memory_view
    a.view_key="body:test"; a.body_entry_key="test"; a.bottom_height=a.canvas.height
    v.enabled=true; v.lifetimes_selected=true
    for _ in 0..<31 { append(&v.trace.steps,e.Memory_Step{label="Release"}) }
    v.trace.steps[30].label="Exit"
    for _ in 0..<12 { append(&v.trace.tracks,e.Memory_Track{name="item",last= -1,uncertain= -1}) }

    frame(a); frame(a)
    ui.push_id(ctx,"Source and diagnostics")
    cnt:=ui.get_container(ctx,"Memory lifetimes")
    ui.pop_id(ctx)
    testing.expect(t,cnt.body.w<cnt.rect.w && cnt.body.h<cnt.rect.h,"Both scrollbars appear on an overflowing trace")
    name:=position(a,"item"); next:=position(a,">")
    testing.expect(t,name.x>=0 && next.x>=0 && position(a,"31 Exit").x<0)

    y:=cnt.body.y+cnt.body.h+ctx.style.scrollbar_size/2
    ui.input_mouse_move(ctx,8,y); frame(a)
    testing.expect(t,ui.scrollbar_at(ctx,{8,y}) && ctx.scrollbar.hovered)
    ui.input_mouse_down(ctx,8,y,.LEFT); frame(a)
    ui.input_mouse_move(ctx,cnt.body.w+40,y+20); frame(a)
    testing.expect(t,ctx.scrollbar.dragging)
    ui.input_mouse_up(ctx,cnt.body.w+40,y+20,.LEFT); frame(a); frame(a)
    far_end:=cnt.scroll.x
    testing.expect_value(t,far_end,cnt.content_size.x+2*ctx.style.padding-cnt.body.w)
    exit_pos:=position(a,"31 Exit")
    testing.expect(t,exit_pos.x>name.x && position(a,"1 Release").x<0 && position(a,"item")==name && position(a,">")==next)
    testing.expect(t,v.cursor==0 && cnt.scroll.y==0 && !ctx.scrollbar.dragging)

    // Click the last column in the first lane, then browse back using the track.
    ui.input_mouse_down(ctx,exit_pos.x+2,name.y+2,.LEFT); ui.input_mouse_up(ctx,exit_pos.x+2,name.y+2,.LEFT)
    frame(a); frame(a)
    testing.expect(t,v.cursor==30 && v.track==1 && cnt.scroll.x==far_end)
    ui.input_mouse_down(ctx,cnt.body.w/2,y,.LEFT); ui.input_mouse_up(ctx,cnt.body.w/2,y,.LEFT)
    frame(a); frame(a)
    testing.expect(t,cnt.scroll.x>0 && cnt.scroll.x<far_end && v.cursor==30)
    memory_jump(a,30,1); frame(a)
    testing.expect(t,cnt.scroll.x==far_end,"Explicit navigation reveals even an already selected step")
    memory_jump(a,0,1); frame(a)
    testing.expect(t,cnt.scroll.x==0 && position(a,"1 Release").x>name.x)

    header_y:=position(a,"1 Release").y
    ui.input_mouse_move(ctx,name.x,name.y)
    ui.input_key_down(ctx,.SHIFT); ui.input_scroll(ctx,0,28); frame(a)
    ui.input_key_up(ctx,.SHIFT); ui.input_scroll(ctx,0,28); frame(a)
    testing.expect(t,cnt.scroll==ui.Vec2{28,28},"Shift-wheel pans horizontally while the ordinary wheel scrolls the rows")
    frame(a)
    testing.expect(t,header_y>=0 && position(a,"1 Release").y==header_y,"Step headings stay visible while the storage lanes scroll vertically")
    resize(&v.trace.steps,2); frame(a)
    testing.expect(t,cnt.scroll.x==0 && cnt.body.h==cnt.rect.h && cnt.body.w<cnt.rect.w,"A short timeline only needs the vertical scrollbar")
}
