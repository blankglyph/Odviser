package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

@test
source_memory_links_exact_tokens_and_timeline_cells :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    src:="package fixture\r\nwork :: proc() {\r\n\tp := new(int); q := new(int)\r\n\tdelete(p); delete(q)\r\n}\r\nother :: proc() {\r\n\tq := new(int); delete(q)\r\n}\r\n"
    entry,_:=memory_test_body(t,src,"work")
    other,_:=memory_test_body(t,src,"other")
    a:=new(Editor); a.view_mode=.Source
    a.catalog=new(e.Catalog); append(&a.catalog.entries,entry,other)
    append(&a.catalog.files,entry.file); a.definition_links_enabled=true
    a.graph_workspace={0,230,760,115}
    c:=&a.ui; ui.init(c,nil,nil); defer ui.destroy(c)
    c.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*8 }; c.text_height=proc(_:ui.Font)->i32 { return 16 }
    a.source_view_content=source_content_for_location(entry.source.file,src,{},true)
    a.source_view_lines,a.source_view_highlights=source_highlight_lines(src)
    for spans in a.source_view_highlights {
        for &span in spans { span.x=f32(span.start*8); span.width=f32((span.end-span.start)*8) }
    }
    a.source_view_width=300
    defer destroy_memory_view(&a.memory_view)
    defer delete(a.source_links.targets)
    defer { source_history_clear(&a.source_history); delete(a.source_history.entries) }
    frame :: proc(a:^Editor) {
        ui.begin(&a.ui)
        graph_header(a)
        if source_memory_active(a) { source_memory_prepare(a) }
        a.bottom_height=230+ui.SPLITTER_WIDTH
        bottom_panel(a,760,604)
        source_view_ui(a)
        ui.end(&a.ui)
    }
    click :: proc(a:^Editor,p:ui.Vec2) {
        ui.input_mouse_down(&a.ui,p.x,p.y,.LEFT); ui.input_mouse_up(&a.ui,p.x,p.y,.LEFT)
        frame(a); frame(a)
    }
    token :: proc(a:^Editor,offset:int,visible:=true) -> ui.Vec2 {
        box:=ui.get_container(&a.ui,"Source view")
        line:=source_line_at_offset(a.source_view_content.text,offset)-1
        for span in a.source_view_highlights[line] {
            if span.offset==offset {
                y:=i32(line)*SOURCE_VIEW_LINE_HEIGHT-box.scroll.y
                assert(!visible || y>=0 && y<box.body.h)
                return {box.body.x+60+a.ui.style.padding+i32(span.x)+2-box.scroll.x,box.body.y+y+a.ui.style.padding+4}
            }
        }
        return {-1,-1}
    }
    click_label :: proc(t:^testing.T,a:^Editor,label:string) {
        for cmd in a.ui.commands {
            if text,ok:=cmd.variant.(ui.Command_Text); ok && text.str==label {
                if label=="Source" && text.pos.y<i32(a.graph_workspace.y) { continue }
                click(a,text.pos+{2,2})
                return
            }
        }
        testing.expectf(t,false,"Missing control %s",label)
    }
    frame(a); frame(a)
    testing.expect(t,!source_link_smoke_text(a,"Memory lifetimes"))
    click_label(t,a,"Memory")
    testing.expect(t,source_link_smoke_text(a,"Memory lifetimes") && source_memory_active(a))
    v:=&a.memory_view
    testing.expect(t,len(v.trace.steps)==0,"Whole-file viewing waits for a procedure selection")
    second_arg:=strings.index(src,"delete(q)")+len("delete(")
    click(a,token(a,second_arg))
    testing.expect(t,v.source_entry==&a.catalog.entries[0] && v.valid && len(v.trace.steps)>0)
    if len(v.trace.steps)==0 || v.track<=0 { return }
    testing.expect_value(t,v.trace.steps[v.cursor].excerpt,"delete(q)")
    testing.expect_value(t,v.trace.tracks[v.track].name,"q")
    first_arg:=strings.index(src,"delete(p)")+len("delete(")
    click(a,token(a,first_arg))
    testing.expect_value(t,v.trace.steps[v.cursor].excerpt,"delete(p)")
    testing.expect_value(t,v.trace.tracks[v.track].name,"p")
    p_release:=token(a,first_arg); has_end_color:=false
    for cmd in c.commands {
        if rect,ok:=cmd.variant.(ui.Command_Rect); ok && rect.color==MEMORY_END &&
           ui.contains(rect.rect,{p_release.x,p_release.y+SOURCE_VIEW_LINE_HEIGHT-5}) { has_end_color=true }
    }
    testing.expect(t,has_end_color,"The released reference receives the lifetime end color")
    cursor,track:=v.cursor,v.track
    for label,i in ([3]string{"Source","Diagnostics","Output"}) {
        click_label(t,a,label)
        expect_inline_memory_controls(t,a,"Definition links")
        testing.expect(t,a.source_tab==i && source_memory_active(a) && !source_link_smoke_text(a,"Storage"))
    }
    click_label(t,a,"Memory lifetimes")
    testing.expect(t,source_link_smoke_text(a,"Storage") && v.cursor==cursor && v.track==track)
    click_label(t,a,"Exit memory")
    testing.expect(t,!source_link_smoke_text(a,"Memory mode") && source_link_smoke_text(a,"Memory"))
    testing.expect(t,!source_link_smoke_text(a,"Memory lifetimes") && source_link_smoke_text(a,"Process output"))
    click_label(t,a,"Memory")
    testing.expect(t,source_link_smoke_text(a,"Storage") && v.cursor==cursor)
    ui.input_key_down(c,.CTRL)
    click(a,token(a,second_arg))
    ui.input_key_up(c,.CTRL)
    testing.expect(t,a.tabs.request.kind==.Definition && a.tabs.request.definition.name=="q" && v.cursor==cursor,
                   "Ctrl-click opens a definition even when the token is a tracked reference")

    source_box:=ui.get_container(c,"Source view")
    source_box.scroll.y=50
    memory_jump(a,0,0); frame(a)
    testing.expect_value(t,source_box.scroll.y,i32(0))
    v.last_drawn_cursor= -1; frame(a)
    store:=v.trace.tracks[v.track].first
    heading:=fmt.tprintf("%d %s",store+1,v.trace.steps[store].label)
    click_target:=ui.Vec2{-1,-1}
    for cmd in c.commands {
        if label,ok:=cmd.variant.(ui.Command_Text); ok && label.str==heading && ui.contains(cmd.clip,label.pos) {
            click_target=label.pos+{3,3}; break
        }
    }
    testing.expect(t,click_target.x>=0,"Allocation step is visible in the timeline")
    if click_target.x>=0 { click(a,click_target) }
    testing.expect_value(t,v.cursor,store)
    testing.expect(t,!v.reveal_source && a.source_view_content.whole_file,"A timeline click highlights source in place")

    source_box.scroll.y=70
    frame(a)
    click(a,token(a,strings.index(src,"other ::")))
    testing.expect(t,v.source_entry==&a.catalog.entries[1] && a.source_view_content.whole_file,"Clicking another procedure switches the trace in the same file")

    a.source_memory={}
    a.source_view_content.text,_=strings.replace_all(src,"new(int)","new(u64)")
    source_memory_focus(a,entry.source.offset)
    source_memory_prepare(a)
    testing.expect(t,!v.valid && strings.contains(v.trace.message,"source has changed"),"A new document revision discards stale source matches")
}

@test
source_memory_hit_retains_the_selected_loop_visit :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    src:=`package fixture
work :: proc() {
    for i in 0..<2 {
        p := new(int)
        delete(p)
    }
}`
    entry,_:=memory_test_body(t,src,"work")
    trace:=e.memory_trace(nil,&entry,nil)
    offset:=strings.index(src,"delete(p)")+len("delete(")
    v:=Memory_View{trace=trace}
    marks:=source_memory_marks(&v,offset,offset+1)
    release_steps:=make([dynamic]int)
    for step,i in trace.steps { if step.label=="Release" { append(&release_steps,i) } }
    testing.expect_value(t,len(release_steps),2)
    if len(release_steps)!=2 { return }
    for at in release_steps {
        v.cursor=at+1
        hit,_,_:=source_memory_hit(&v,marks,offset,offset+1)
        testing.expect_value(t,hit.step,at)
        testing.expect_value(t,hit.track,trace.steps[at].track)
    }
}
