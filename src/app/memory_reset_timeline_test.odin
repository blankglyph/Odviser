package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

reset_test_panel :: proc(a:^Editor) { cleanup_result_panel(a,{0,0,1400,1400}) }
reset_test_texts :: proc(a:^Editor) -> map[string]bool {
    seen:=make(map[string]bool,context.temp_allocator)
    for c in a.ui.commands { if text,ok:=c.variant.(ui.Command_Text); ok { seen[text.str]=true } }
    return seen
}
reset_test_select :: proc(a:^Editor,procedure:string,nth:=0) -> bool {
    v:=&a.cleanup_review; count:=0
    for reset,i in v.index.resets {
        if a.catalog.entries[reset.site.entry].name!=procedure { continue }
        if count==nth { select_cleanup_reset(v,i); return true }
        count+=1
    }
    return false
}

@test
memory_reset_timeline_reads_one_reset_as_time :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/cleanup_review"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Resets
    if !testing.expect(t,reset_test_select(a,"review")) { return }
    kinds:bit_set[e.Cleanup_Kind]
    for item in v.result.items { kinds+={item.kind} }
    testing.expect(t,.Allocation in kinds && kinds&{.At_Reset,.External_Store,.Prior_Store}!={} && kinds&{.Later_Read,.Unknown_Call}!={})

    ui.begin(&a.ui); reset_test_panel(a); ui.end(&a.ui)
    texts:=reset_test_texts(a)
    for needle in ([]string{"Before the reset","After the reset","Earlier reset or allocator creation"}) {
        testing.expectf(t,texts[needle],"Missing %s",needle)
    }
    cut:=false
    for s in texts { if strings.has_prefix(s,"Arena reset  ·  review:") { cut=true } }
    testing.expect(t,cut)
    for kind in kinds {
        testing.expectf(t,texts[cleanup_kind_title(kind)],"Missing heading for %v",kind)
        testing.expectf(t,texts[reset_timeline_note(kind)],"Missing note for %v",kind)
    }

    // Group rules span the chart, while rules between sites stay in the label column.
    plot_start:i32
    for command in a.ui.commands {
        if text,ok:=command.variant.(ui.Command_Text); ok && text.str=="Before the reset" { plot_start=text.pos.x-a.ui.style.padding; break }
    }
    ui.push_id(&a.ui,"Cleanup results")
    sites:=ui.get_container(&a.ui,"Sites")
    ui.pop_id(&a.ui)
    row_rules,group_rules:=0,0
    for command in a.ui.commands {
        if command.clip!=sites.body { continue }
        divider,ok:=command.variant.(ui.Command_Rect)
        if !ok || divider.rect.h!=1 || divider.rect.x>=plot_start { continue }
        if divider.color==MEMORY_GRID_BORDER {
            row_rules+=1
            testing.expect(t,divider.rect.x+divider.rect.w<plot_start)
        } else if divider.color==a.ui.style.colors[.BORDER] && divider.rect.x+divider.rect.w>plot_start {
            group_rules+=1
        }
    }
    testing.expect(t,row_rules>0)
    testing.expect_value(t,group_rules,card(kinds)-1)

    // A row selects its site for the Source evidence panel.
    target:= -1
    for item,i in v.result.items {
        if item.kind!=.Allocation { continue }
        unique:=true
        for other,j in v.result.items { if j!=i && other.site.label==item.site.label { unique=false } }
        if unique { target=i; break }
    }
    if !testing.expect(t,target>=0) { return }
    path_test_click(t,a,reset_test_panel,v.result.items[target].site.label,true)
    testing.expect_value(t,v.finding,target)

    // A filter keeps only its group.
    path_test_click(t,a,reset_test_panel,"Later uses (")
    testing.expect(t,v.section==.Later_Uses && v.finding== -1)
    ui.begin(&a.ui); reset_test_panel(a); ui.end(&a.ui)
    texts=reset_test_texts(a)
    testing.expect(t,!texts[cleanup_kind_title(.Allocation)] && (texts[cleanup_kind_title(.Later_Read)] || texts[cleanup_kind_title(.Unknown_Call)]))

    ui.input_key_down(&a.ui,.RIGHT); ui.input_key_up(&a.ui,.RIGHT)
    ui.begin(&a.ui); reset_test_panel(a); ui.end(&a.ui)
    testing.expect_value(t,v.section,.All)

    draw_narrow :: proc(a:^Editor) {
        if a.popup==.MemoryFilterChoice { ui.capture_root(&a.ui,ui.get_container(&a.ui,popup_title(a.popup))) }
        cleanup_result_panel(a,{0,0,260,720})
        popup_ui(a,800,740)
    }
    path_test_click(t,a,draw_narrow,"All (")
    if !testing.expect(t,a.popup==.MemoryFilterChoice && v.filter_menu.choice==.Reset_Results) { return }
    path_test_click(t,a,draw_narrow,"References (")
    testing.expect(t,a.popup==.None && v.section==.References)
    ui.begin(&a.ui); reset_test_panel(a); ui.end(&a.ui)
    texts=reset_test_texts(a)
    testing.expect(t,!texts[cleanup_kind_title(.Allocation)] &&
                     (texts[cleanup_kind_title(.At_Reset)] || texts[cleanup_kind_title(.External_Store)] ||
                      texts[cleanup_kind_title(.Prior_Store)]))
}

@test
memory_reset_timeline_starts_at_the_previous_reset :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/cleanup_review"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Resets
    // successive resets `first` twice: the second reset's lifetime starts at the first.
    resets:=make([dynamic]int,context.temp_allocator)
    for reset,i in v.index.resets { if a.catalog.entries[reset.site.entry].name=="successive" && strings.contains(reset.site.text,"&first") { append(&resets,i) } }
    if !testing.expect(t,len(resets)==2) { return }
    later:=resets[0] if v.index.resets[resets[0]].site.order>v.index.resets[resets[1]].site.order else resets[1]
    earlier:=resets[1] if later==resets[0] else resets[0]
    testing.expect_value(t,reset_timeline_previous(&v.index,v.index.resets[later]),earlier)
    testing.expect_value(t,reset_timeline_previous(&v.index,v.index.resets[earlier]),-1)
}

@test
memory_reset_timeline_resizes_and_scrolls_overflowing_text :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/cleanup_review"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Resets
    if !testing.expect(t,reset_test_select(a,"review")) { return }
    // Keep the first visible group and force its first label to overflow.
    title::"allocation_name_that_needs_a_wider_column_to_show_the_final_suffix"
    for &item in v.result.items {
        if item.kind==.At_Reset { item.site.label=title; break }
    }
    frame :: proc(a:^Editor) {
        ui.begin(&a.ui); cleanup_result_panel(a,{0,0,560,720}); ui.end(&a.ui)
    }
    ctx:=&a.ui
    a.reset_label_width=155
    frame(a)
    ui.push_id(ctx,"Cleanup results")
    sites:=ui.get_container(ctx,"Sites")
    ui.pop_id(ctx)
    labels,divider,chart:=reset_timeline_columns(sites.body,ctx.style.padding,a.reset_label_width)
    testing.expect(t,reset_test_texts(a)[title],"The renderer receives the complete site label")
    testing.expect(t,v.reset_timelines[.All].label_extent>labels.w && v.reset_timelines[.All].chart_extent>chart.w)

    cursor:=ui.Vec2{divider.x+divider.w/2,divider.y+70}
    ui.input_mouse_move(ctx,cursor.x,cursor.y)
    frame(a)
    testing.expect(t,a.reset_timeline_resize_cursor)
    ui.input_mouse_down(ctx,cursor.x,cursor.y,.LEFT)
    frame(a)
    cursor.x+=65
    ui.input_mouse_move(ctx,cursor.x,cursor.y)
    frame(a)
    ui.input_mouse_up(ctx,cursor.x,cursor.y,.LEFT)
    frame(a)
    testing.expect_value(t,a.reset_label_width,i32(220))
    testing.expect(t,a.persistence.workspace_dirty && v.finding== -1)

    labels,_,chart=reset_timeline_columns(sites.body,ctx.style.padding,a.reset_label_width)
    ui.input_mouse_move(ctx,labels.x+8,labels.y+40)
    ui.input_key_down(ctx,.SHIFT)
    ui.input_scroll(ctx,0,3000)
    frame(a)
    ui.input_key_up(ctx,.SHIFT)
    testing.expect_value(t,v.reset_horizontal_scroll,ui.Vec2{v.reset_timelines[.All].label_extent-labels.w,0})
    testing.expect_value(t,sites.scroll.y,i32(0))
    suffix_reachable:=false
    for item in ctx.commands {
        if text,ok:=item.variant.(ui.Command_Text); ok && text.str==title {
            suffix_reachable=text.pos.x+ctx.text_width(ctx.style.font,title)<=item.clip.x+item.clip.w
        }
    }
    testing.expect(t,suffix_reachable,"Scrolling to the end reveals the suffix")

    ui.input_mouse_move(ctx,chart.x+8,chart.y+40)
    ui.input_scroll(ctx,3000,0)
    frame(a)
    testing.expect_value(t,v.reset_horizontal_scroll.y,v.reset_timelines[.All].chart_extent-chart.w)
    ui.input_scroll(ctx,0,70)
    frame(a); frame(a)
    testing.expect(t,sites.scroll.y>0,"Vertical scrolling still moves both columns together")

    // The same double-click fits as much as possible in a narrow viewport
    // and fits the complete label when space allows.
    fit :: proc(a:^Editor,divider:ui.Rect,draw:proc(a:^Editor)) {
        ctx:=&a.ui
        point:=ui.Vec2{divider.x+divider.w/2,divider.y+70}
        ui.input_mouse_move(ctx,point.x,point.y)
        ui.input_mouse_down(ctx,point.x,point.y,.LEFT,2)
        ui.begin(ctx); draw(a); ui.end(ctx)
        ui.input_mouse_up(ctx,point.x,point.y,.LEFT)
        ui.begin(ctx); draw(a); ui.end(ctx)
    }
    narrow :: proc(a:^Editor) { cleanup_result_panel(a,{0,0,560,720}) }
    _,divider,_=reset_timeline_columns(sites.body,ctx.style.padding,a.reset_label_width)
    a.persistence.workspace_dirty=false
    fit(a,divider,narrow)
    testing.expect(t,a.persistence.workspace_dirty && v.finding== -1 && v.reset_horizontal_scroll.x==0)
    labels,_,chart=reset_timeline_columns(sites.body,ctx.style.padding,a.reset_label_width)
    testing.expect(t,labels.w<v.reset_timelines[.All].label_extent)
    testing.expect_value(t,chart.w,min(180,(labels.w+chart.w)/3))

    ui.begin(ctx); reset_test_panel(a); ui.end(ctx)
    _,divider,_=reset_timeline_columns(sites.body,ctx.style.padding,a.reset_label_width)
    fit(a,divider,reset_test_panel)
    labels,_,chart=reset_timeline_columns(sites.body,ctx.style.padding,a.reset_label_width)
    testing.expect_value(t,a.reset_label_width,v.reset_timelines[.All].label_extent)
    testing.expect(t,labels.w==a.reset_label_width && chart.w>=180)
}

@test
reset_selection_publishes_after_worker_and_discards_cancelled_results :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/cleanup_review",ready=false); defer path_test_close(a)
    await_memory_review(a)
    v:=&a.cleanup_review
    if !testing.expect(t,v.ready && len(v.index.resets)>0) { return }
    testing.expect(t,v.lookup.index==&v.index && v.lookup.overview==&v.overview)
    expected:=e.cleanup_findings(&v.index,0)
    request_cleanup_reset(v,0)
    prepare_cleanup_review(a)
    if !testing.expect(t,!v.ready && v.pending!=nil && v.pending.selecting_reset && v.reset_requested) { return }
    testing.expect(t,len(v.result.items)==0)
    await_memory_review(a)
    testing.expect(t,v.ready && !v.reset_requested && v.index.stop==nil)
    testing.expect_value(t,v.result.limited,expected.limited)
    if testing.expect_value(t,len(v.result.items),len(expected.items)) {
        for item,i in expected.items { testing.expect(t,v.result.items[i]==item) }
    }
    request_cleanup_reset(v,0)
    prepare_cleanup_review(a)
    dismiss_cleanup_review(v)
    await_memory_review(a)
    testing.expect(t,v.ready && v.pending==nil && !v.reset_requested && len(v.result.items)==0)
}
