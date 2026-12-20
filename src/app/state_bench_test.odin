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
        input:=os.get_env("ODVISER_STATE_INPUT",context.allocator)
        expected:=e.join_path(root,"engine","jobs.odin")
        if input=="core" { expected=e.join_path(root,"bytes","buffer.odin") }
        if input=="contracts" { expected=e.join_path(root,"main.odin") }
        if !testing.expect(t,root!="" && (input=="deep" || os.is_file(expected))) { return }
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
        if input=="contracts" { state_bench_contracts(t,a,mode,capture); return }
        if input!="" {
            state_bench_input(t,a,input,mode,capture)
            return
        }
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
        click :: proc(a:^Editor) { state_bench_click(a,STATE_ACTION) }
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
when ODIN_TEST && #config(ODVISER_STATE_BENCH,false) {
    // Run on a disposable copy of tests/fixtures/state_contracts.
    state_bench_contracts :: proc(t:^testing.T,a:^Editor,mode,capture:string) {
        v:=&a.state_explorer
        a.local_root=""
        open_source(a,{file=e.join_path(a.root,"main.odin"),line=1},.New_Tab)
        for _ in 0..<10 { ui_frame(a) }
        if !testing.expect(t,v.builds==0 && v.queries==0) { return }
        start:=time.tick_now()
        main_menu_run(a,.ReadOnlyContracts); service_editor_tab_request(a)
        p:=state_page(a)
        if !testing.expect(t,p!=nil && p.contracts) { return }
        for _ in 0..<1200 {
            ui_frame(a)
            if p.error!="" || p.result.status==.Ready { break }
        }
        first:=time.duration_milliseconds(time.tick_since(start))
        if !testing.expect(t,len(p.rows)==10 && map_test_text(a,"Violated · state_contracts.indirect(r)")) { return }
        if capture!="" { _=os.write_entire_file(e.cat(capture,"-contracts.png"),gfx.screenshot_png()) }
        start=time.tick_now()
        state_bench_click(a,"Needs review")
        filter:=time.duration_milliseconds(time.tick_since(start))
        if !testing.expect(t,p.issues_only && len(p.rows)==6) { return }
        for _ in 0..<20 { ui_frame(a) }
        testing.expect(t,v.queries==1 && v.explanations==0 && v.builds==1)
        start=time.tick_now()
        state_bench_click(a,"Violated · state_contracts.indirect(r)"); ui_frame(a)
        opened:=time.duration_milliseconds(time.tick_since(start))
        page:=state_page(a)
        if !testing.expect(t,page!=nil && page.inputs.effect==.Indirect && len(page.rows)==4 &&
            map_test_text(a,"Contract violated",false) && v.queries==2 && v.builds==1) { return }
        if capture!="" { _=os.write_entire_file(e.cat(capture,"-violation.png"),gfx.screenshot_png()) }
        fmt.printf("mode=%s contracts_ms=%.3f filter_ms=%.3f violation_ms=%.3f builds=%d queries=%d\n",
            mode,first,filter,opened,v.builds,v.queries)
    }

    state_bench_click :: proc(a:^Editor,label:string) {
        for command in a.ui.commands {
            if text,ok:=command.variant.(ui.Command_Text); ok && text.str==label {
                x,y:=text.pos.x+3,text.pos.y+3
                ui.input_mouse_down(&a.ui,x,y,.LEFT); ui.input_mouse_up(&a.ui,x,y,.LEFT)
                break
            }
        }
        ui_frame(a)
        service_editor_tab_request(a)
    }

    state_bench_input :: proc(t:^testing.T,a:^Editor,input,mode,capture:string) {
        deep:=input=="deep"
        pkg,name:=e.join_path(a.root,"engine"),"body_input"
        if deep { pkg,name=a.root,"step_9999" }
        if input=="core" { pkg,name=e.join_path(a.root,"bytes"),"buffer_write_slice" }
        d:=a.catalog.navigation.names[{pkg,name}]
        if !testing.expect(t,d!=nil) { return }
        a.view_mode=.VisualCode
        open_procedure_root(a,d)
        original:=a.tabs.active
        a.profile.count=1; a.profile.selected=true
        a.local_root=""
        for _ in 0..<20 { ui_frame(a) }
        pending:=a.catalog.syntax_pending
        v:=&a.state_explorer
        if !testing.expect(t,v.builds==0 && v.queries==0 && v.badge_queries==0 && pending==(mode=="cached")) { return }
        if !testing.expect(t,map_test_text(a,STATE_INPUT_ACTION)) { return }
        if mode=="preload" { a.memory_preload_disabled=false; service_memory_preload(a) }
        start:=time.tick_now()
        state_bench_click(a,STATE_INPUT_ACTION)
        p:=state_page(a)
        if !testing.expect(t,p!=nil) { return }
        for _ in 0..<1200 {
            ui_frame(a)
            if p.error!="" || p.result.status==.Ready { break }
        }
        label:=time.duration_milliseconds(time.tick_since(start))
        if !testing.expectf(t,p.inputs.parameter!=nil && p.inputs.effect==.Indirect && map_test_text(a,"Indirect mutation",false),"Parameter result %s",p.error) { return }
        if input=="expectations" {
            // Exercise an actual metadata edit only on the disposable desktop
            // benchmark snapshot. Do not replace any existing expectations.
            items,problem:=e.read_state_expectations(a.root)
            if !testing.expect(t,problem=="" && len(items)==0 && map_test_text(a,"Expect read-only")) { return }
            start=time.tick_now()
            state_bench_click(a,"Expect read-only"); ui_frame(a)
            save:=time.duration_milliseconds(time.tick_since(start))
            if !testing.expectf(t,map_test_text(a,"Contract violated",false) && map_test_text(a,"Remove expectation"),"%s",a.status) { return }
            if capture!="" { _=os.write_entire_file(e.cat(capture,"-saved.png"),gfx.screenshot_png()) }
            start=time.tick_now()
            main_menu_run(a,.ReadOnlyContracts); service_editor_tab_request(a); ui_frame(a)
            review:=time.duration_milliseconds(time.tick_since(start))
            list:=state_page(a)
            if !testing.expect(t,list!=nil && list.contracts && len(list.rows)==1 && map_test_text(a,"Remove saved")) { return }
            if capture!="" { _=os.write_entire_file(e.cat(capture,"-review.png"),gfx.screenshot_png()) }
            for _ in 0..<20 { ui_frame(a) }
            start=time.tick_now()
            state_bench_click(a,"Remove saved"); ui_frame(a)
            remove:=time.duration_milliseconds(time.tick_since(start))
            items,problem=e.read_state_expectations(a.root)
            testing.expect(t,problem=="" && len(items)==0 && len(list.rows)==0 && v.builds==1 && v.queries==2 && v.explanations==1)
            fmt.printf("mode=%s first_label_ms=%.3f save_ms=%.3f review_ms=%.3f remove_ms=%.3f builds=%d queries=%d\n",
                mode,label,save,review,remove,v.builds,v.queries)
            return
        }
        trace:=&p.inputs.traces[.Indirect]
        if !testing.expect(t,trace.more==deep && len(trace.hops)==(STATE_INPUT_PAGE if deep else 2)) { return }
        if input=="core" {
            last:=trace.hops[1]
            testing.expect(t,last.parameter.key.entry.name=="buffer_write" && last.use.kind==.Write &&
                state_path_text(trace.path[:])==".last_read" && p.inputs.parameter.proof[.Unknown].use==0)
        } else if !deep {
            last:=trace.hops[1]
            owner:=last.parameter.key.entry
            // The returned node exposes the earlier add_socket write on
            // the same line as body_link. Both calls are one hop away.
            first:=trace.hops[0]
            callee,source:=e.state_return_source(p.inputs.index,first.parameter,first.use)
            testing.expect(t,callee!=nil && callee.key.entry.name=="node_by_id" && source.result==1)
            testing.expect(t,owner.name=="add_socket" && last.use.kind==.Read_Write &&
                e.source_slice(owner.file,last.use.token)=="append" && state_path_text(trace.path[:])==".graph.nodes[].inputs")
        }
        if capture!="" { _=os.write_entire_file(e.cat(capture,"-input.png"),gfx.screenshot_png()) }
        for _ in 0..<20 { ui_frame(a) }
        testing.expect(t,v.builds==1 && v.queries==1 && v.explanations==1)
        switch_editor_tab(a,original); ui_frame(a)
        if !testing.expect(t,map_test_text(a,"Indirect mutation")) { return }
        if capture!="" { _=os.write_entire_file(e.cat(capture,"-badge.png"),gfx.screenshot_png()) }
        badge_queries:=v.badge_queries
        for _ in 0..<20 { ui_frame(a) }
        testing.expect(t,v.badge_queries==badge_queries && v.queries==1)
        start=time.tick_now()
        state_bench_click(a,"Indirect mutation"); ui_frame(a)
        reuse:=time.duration_milliseconds(time.tick_since(start))
        second:=state_page(a)
        if !testing.expect(t,second!=nil && second!=p && second.inputs.effect==.Indirect && v.builds==1 && v.queries==2) { return }
        // Independently measure a fresh explanation on a ready index. Deep
        // graphs also exercise continuation without replaying earlier hops.
        state_input_rows(a,second,.Indirect,true)
        second.inputs.traces[.Indirect]={}
        ui_frame(a)
        start=time.tick_now()
        state_bench_click(a,"Through calls")
        explain:=time.duration_milliseconds(time.tick_since(start))
        page:=&second.inputs.traces[.Indirect]
        if !testing.expect(t,!second.inputs.uses && len(page.hops)==len(trace.hops) && v.explanations==3) { return }
        if deep {
            state_activate_row(a,second,len(second.rows)-1,false)
            testing.expect(t,page.more && len(page.hops)==2*STATE_INPUT_PAGE && len(trace.hops)==STATE_INPUT_PAGE)
        }
        if input=="core" {
            // The copy into b.buf is now modeled. Its byte source has no
            // unresolved call and shows the builtin read under Uses.
            state_request(a,{parameter={a.catalog.navigation.names[{pkg,"buffer_write"}],1}})
            service_editor_tab_request(a); ui_frame(a)
            testing.expect(t,state_page(a).inputs.effect==.Read_Only && map_test_text(a,"Read · builtin.copy",false))
            if capture!="" { _=os.write_entire_file(e.cat(capture,"-copy.png"),gfx.screenshot_png()) }
            state_request(a,{parameter={a.catalog.navigation.names[{pkg,"buffer_length"}],0}})
            service_editor_tab_request(a); ui_frame(a)
            testing.expect(t,state_page(a).inputs.effect==.Read_Only && map_test_text(a,"Odin does not enforce",false))
            if capture!="" { _=os.write_entire_file(e.cat(capture,"-read.png"),gfx.screenshot_png()) }
        }
        if mode!="preload" { testing.expect(t,a.cleanup_review.pending==nil && !a.cleanup_review.ready) }
        fmt.printf("mode=%s first_label_ms=%.3f second_input_ms=%.3f explanation_ms=%.3f syntax_pending=%t hops=%d builds=%d queries=%d badge_queries=%d\n",
            mode,label,reuse,explain,pending,len(trace.hops),v.builds,v.queries,v.badge_queries)
        if input=="project" { state_bench_field(t,a,mode,capture) }
    }

    state_bench_field :: proc(t:^testing.T,a:^Editor,mode,capture:string) {
        // Reopen a field with many callers on the already attached index.
        new_editor_tab(a)
        tab:=a.tabs.items[a.tabs.active]
        tab.map_kind=.State
        p:=new_state_page(); tab.state_page=p
        set_state_key(p,{file="engine/model.odin",owner="Node",field="inputs"})
        service_state(a); ui_frame(a)
        if !testing.expectf(t,p.result.status==.Ready,"Field result %s",p.error) { return }
        start:=time.tick_now()
        state_bench_click(a,"Through calls")
        first:=time.duration_milliseconds(time.tick_since(start))
        found:=p.inputs.callers
        if !testing.expect(t,p.inputs.through && len(found.examples)>found.inputs && found.inputs>0) { return }
        if capture!="" { _=os.write_entire_file(e.cat(capture,"-field.png"),gfx.screenshot_png()) }
        state_bench_click(a,"Back to direct sites")
        if !testing.expect(t,!p.inputs.through) { return }
        start=time.tick_now()
        state_bench_click(a,"Through calls")
        cached:=time.duration_milliseconds(time.tick_since(start))
        for _ in 0..<20 { ui_frame(a) }
        v:=&a.state_explorer
        testing.expect(t,p.inputs.through && &found.examples[0]==&p.inputs.callers.examples[0] &&
            v.queries==3 && v.builds==1 && v.explanations==3)
        for example,i in found.examples {
            if i==0 || example.hops[0].parameter!=found.examples[i-1].hops[0].parameter { continue }
            start=time.tick_now()
            state_activate_row(a,p,i,false); service_editor_tab_request(a); ui_frame(a)
            opened:=time.duration_milliseconds(time.tick_since(start))
            page:=state_page(a)
            testing.expect(t,page!=p && page.inputs.effect==.Indirect && v.explanations==4 && v.builds==1 &&
                slice.equal(page.inputs.traces[.Indirect].hops[:],example.hops))
            if capture!="" { _=os.write_entire_file(e.cat(capture,"-example.png"),gfx.screenshot_png()) }
            fmt.printf("mode=%s field_first_ms=%.3f field_cached_ms=%.3f field_open_ms=%.3f examples=%d inputs=%d limited=%t\n",
                mode,first,cached,opened,len(found.examples),found.inputs,found.limited)
            return
        }
        testing.expect(t,false,"Expected two examples for at least one input")
    }
}
