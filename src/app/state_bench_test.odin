package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:testing"
import "core:time"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Opt-in, run alone on a disposable snapshot via tools/state_bench/desktop.py.
// Measure through SDL presentation, including the editor's 60 Hz frame cap.
when ODIN_TEST && #config(ODVISER_STATE_BENCH,false) {
    @test
    state_desktop_benchmark :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=os.get_env("ODVISER_STATE_SNAPSHOT",context.allocator)
        mode:=os.get_env("ODVISER_STATE_MODE",context.allocator)
        if !testing.expect(t,root!="" && os.is_file(e.join_path(root,"engine","jobs.odin"))) { return }
        capture:=os.get_env("ODVISER_STATE_CAPTURE",context.allocator)
        if !testing.expect(t,gfx.open_window(1440,920,"State Explorer",capture!="")) { return }
        defer gfx.close_window()
        ui_font=gfx.fallback_font(); source_font=ui_font
        heading_font=gfx.styled_font(ui_font,{.BOLD})
        italic_font=gfx.styled_font(ui_font,{.ITALIC})
        bold_italic_font=gfx.styled_font(ui_font,{.BOLD,.ITALIC})
        a:=switch_test_open(t,test_project_path(t,"state-paint"),root); defer switch_test_close(a)
        a.ui.text_width=proc(font:ui.Font,text:string)->i32 { return i32(gfx.measure(ui_font_face(font),text,f32(ui_font_size(font))).x) }
        a.ui.text_height=proc(font:ui.Font)->i32 { return ui_font_size(font)+2 }
        a.memory_preload_disabled=true; a.window_was_focused=true
        for !e.job_done(a.index_job) { time.sleep(time.Millisecond) }
        for _ in 0..<10000 {
            service_index_job(a)
            if a.catalog!=nil { break }
            time.sleep(time.Millisecond)
        }
        if !testing.expect(t,a.catalog!=nil) { return }
        if mode!="cached" { _=request_project_syntax(a); index_cache_test_service(t,a) }
        ensure_editor_tab(a)
        open_source(a,{file=e.join_path(root,"engine","jobs.odin"),line=25},.New_Tab)
        a.definition_links_enabled=false
        a.source_side_tab=.Outline
        at:=source_outline_find(a.source_outline.symbols[:],"exit_code")
        source_outline_jump(a,at)
        a.profile.count=1; a.profile.selected=true
        a.local_root="" // Keep any concurrent Memory preload in memory.
        for _ in 0..<3 { ui_frame(a) }
        idle:[20]f64
        for &ms in idle {
            ui_frame(a)
            for v in a.profile.frame[:int(Profile_Stage.Present)] { ms+=v }
        }
        slice.sort(idle[:])
        fmt.printf("source_p50_ms=%.3f source_p95_ms=%.3f syntax_pending=%t\n",idle[9],idle[18],a.catalog.syntax_pending)
        if mode=="idle" { return }
        if !testing.expect(t,a.state_explorer.build==nil && (mode=="cached")==a.catalog.syntax_pending) { return }
        if mode=="preload" { a.memory_preload_disabled=false; service_memory_preload(a) }
        click :: proc(a:^Editor) {
            for command in a.ui.commands {
                if text,ok:=command.variant.(ui.Command_Text); ok && text.str==STATE_ACTION {
                    x,y:=text.pos.x+3,text.pos.y+3
                    ui.input_mouse_down(&a.ui,x,y,.LEFT); ui.input_mouse_up(&a.ui,x,y,.LEFT)
                    break
                }
            }
            ui_frame(a)
            service_editor_tab_request(a)
        }
        start:=time.tick_now()
        click(a)
        p:=state_page(a)
        if !testing.expect(t,p!=nil) { return }
        for _ in 0..<1200 {
            ui_frame(a)
            if p.error!="" || p.result.status==.Ready { break }
        }
        painted:=time.duration_milliseconds(time.tick_since(start))
        if !testing.expectf(t,p.result.status==.Ready && p.result.writers==1 && p.visible_sites==6,"Result: %s",p.error) { return }
        pending:=a.cleanup_review.pending!=nil
        if mode!="preload" { testing.expect(t,!pending && !a.cleanup_review.ready) }
        if capture!="" {
            _=os.write_entire_file(e.cat(capture,".png"),gfx.screenshot_png())
            state_activate_row(a,p,1,false); service_editor_tab_request(a); ui_frame(a)
            _=os.write_entire_file(e.cat(capture,"-source.png"),gfx.screenshot_png())
        }
        ready:[20]f64
        for &ms in ready {
            ui_frame(a)
            for v in a.profile.frame[:int(Profile_Stage.Present)] { ms+=v }
        }
        slice.sort(ready[:])
        testing.expect(t,a.state_explorer.builds==1 && a.state_explorer.queries==1)
        // Dispatch the same declaration into another independent results tab.
        switch_editor_tab(a,a.tabs.active-1)
        ui_frame(a)
        again:=time.tick_now()
        click(a); ui_frame(a)
        reuse:=time.duration_milliseconds(time.tick_since(again))
        testing.expect(t,state_page(a).result.status==.Ready && a.state_explorer.builds==1 && a.state_explorer.queries==2)
        fmt.printf("mode=%s first_paint_ms=%.3f reused_paint_ms=%.3f results_p50_ms=%.3f results_p95_ms=%.3f memory_pending=%t builds=%d queries=%d\n",
            mode,painted,reuse,ready[9],ready[18],pending,a.state_explorer.builds,a.state_explorer.queries)
    }
}
