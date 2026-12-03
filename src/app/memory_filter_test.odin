package main

import "core:mem"
import "core:strings"
import e "../engine"
import "core:testing"
import ui "../ui"

@test
memory_filter_keeps_section_selection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers",true)
    selected:=a.cleanup_review.item
    path_test_click(t,a,path_test_overview,"Owners (")
    path_test_click(t,a,path_test_overview,"Procedures (")
    testing.expect_value(t,a.cleanup_review.item,selected)
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    has_search:=false
    for cmd in a.ui.commands { if text,ok:=cmd.variant.(ui.Command_Text); ok && text.str=="Search procedures" { has_search=true } }
    testing.expect(t,has_search,"Procedures needs a searchable list")
}

filter_test_type :: proc(t:^testing.T,a:^Editor,hint,text:string) {
    path_test_click(t,a,path_test_overview,hint,true)
    ui.input_text(&a.ui,text)
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
}
@test
memory_filter_groups_keep_source_identity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_filters"); defer path_test_close(a)
    v:=&a.cleanup_review
    path_test_click(t,a,path_test_overview,"Allocators (")
    filter_test_type(t,a,"Search allocators","aReNa")
    path_test_click(t,a,path_test_overview,"Package",true)
    list:=&v.lists[.Allocators]
    names:=make(map[string]bool)
    for r in list.rows { x:=v.overview.allocators[r.item]; if x.kind==.Arena { names[r.title]=true } }
    testing.expect_value(t,len(names),2)
    path_test_click(t,a,path_test_overview,"+ other · other")
    path_test_click(t,a,path_test_overview,"arena · other.second")
    first:=v.item
    testing.expect(t,first>=0 && v.has_site && a.catalog.entries[v.site.entry].name=="second")
    path_test_click(t,a,path_test_overview,"+ filters")
    path_test_click(t,a,path_test_overview,"arena · filters.first")
    testing.expect(t,first!=v.item && a.catalog.entries[v.site.entry].name=="first")
    // Scope a domain shared by both files to one file even in grouped mode.
    path_test_click(t,a,path_test_overview,"Clear",true)
    filter_test_type(t,a,"Search allocators","context.allocator other/other.odin")
    path_test_click(t,a,path_test_overview,"File",true)
    testing.expect_value(t,list.count,1)
    if testing.expect(t,len(list.hits)==1) { testing.expect_value(t,list.hits[0].group,"other/other.odin") }
    path_test_click(t,a,path_test_overview,"Show selected row outside filter")
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    testing.expect(t,!list.selected_hidden && list.filter.length==0 && a.catalog.entries[v.site.entry].name=="first")
    path_test_click(t,a,path_test_overview,"Owners (")
    filter_test_type(t,a,"Search owners","hOLDer.name")
    testing.expect_value(t,v.lists[.Owners].count,1)
    path_test_click(t,a,path_test_overview,"Holder.name",true)
    testing.expect_value(t,v.overview.owners[v.item].label,"Holder.name")
    path_test_click(t,a,path_test_overview,"Allocators (")
    testing.expect(t,a.catalog.entries[v.site.entry].name=="first" && list.filter.group==.File)
}

@test
memory_filter_separates_hazards_and_notes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_individual/project"); defer path_test_close(a)
    v:=&a.cleanup_review
    filter_test_type(t,a,"Search warnings","BUDDY_DOUBLE double_free")
    path_test_click(t,a,path_test_overview,"Confirmed",true)
    path_test_click(t,a,path_test_overview,"Finding kind",true)
    path_test_click(t,a,path_test_overview,"+ Double free (1)")
    path_test_click(t,a,path_test_overview,"twice is released twice")
    selected:=v.item; choice:=v.path_choice
    if !testing.expect(t,selected>=0 && choice.valid) { return }
    testing.expect_value(t,v.overview.warnings[selected].kind,.Double_Free)
    path_test_click(t,a,path_test_overview,"Possible",true)
    testing.expect(t,v.lists[.Warnings].count==0 && v.lists[.Warnings].selected_hidden)
    path_test_click(t,a,path_test_overview,"Confirmed",true)
    testing.expect(t,v.item==selected && v.path_choice==choice && !v.lists[.Warnings].selected_hidden)
    path_test_click(t,a,path_test_overview,"Notes (")
    filter_test_type(t,a,"Search notes","arena_noop")
    notes:=&v.lists[.Notes]
    testing.expect(t,notes.count>0)
    for hit in notes.hits { testing.expect_value(t,notes.rows[hit.row].level,.Information) }
    path_test_click(t,a,path_test_overview,"Warnings (")
    testing.expect(t,v.item==selected && v.path_choice==choice)
    testing.expect_value(t,v.lists[.Warnings].filter.level,.Confirmed)
}

@test
memory_filter_returns_from_the_selected_reset :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
    v:=&a.cleanup_review
    filter_test_type(t,a,"Search warnings","State.title")
    path_test_click(t,a,path_test_overview,"Reaches its end",true)
    path_test_click(t,a,path_test_overview,"Temp memory stored in State.title")
    path_test_click(t,a,path_test_details,"context.temp_allocator   (deferred)",true)
    if !testing.expect(t,v.site_reset>=0) { return }
    selection:=v.selection
    path_test_click(t,a,path_test_inspector,"Review this reset")
    testing.expect_value(t,v.page,.Resets)
    testing.expect(t,v.reset==selection.site_reset && a.catalog.entries[v.index.resets[v.reset].site.entry].name=="frame")
    path_test_click(t,a,proc(a:^Editor){cleanup_result_panel(a,{0,0,1400,1000})},"Overview",true)
    testing.expect(t,v.page==.Overview && v.selection==selection)
    f:=v.lists[.Warnings].filter
    testing.expect(t,f.trace==.Complete && string(f.bytes[:f.length])=="State.title")
}

@test
memory_filter_graph_restores_original_search :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    v:=&a.cleanup_review
    filter_test_type(t,a,"Search warnings","two_callers")
    path_test_click(t,a,path_test_overview,"File",true)
    path_test_click(t,a,path_test_overview,"+ calls.odin (1)",true)
    path_test_click(t,a,path_test_overview,"leaked   ·")
    selected:=v.item; choice:=v.path_choice
    path_test_click(t,a,path_test_inspector,"Open source")
    testing.expect(t,a.view_mode==.Source && a.source_view_target_line==10)
    switch_editor_tab(a,0)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    graph:=a.tabs.active
    path_test_step(t,a,"two_callers","remember()",.Result)
    switch_editor_tab(a,0)
    path_test_click(t,a,path_test_overview,"Clear",true)
    filter_test_type(t,a,"Search warnings","different search")
    switch_editor_tab(a,graph)
    path_test_click(t,a,path_test_graph,"Previous step")
    path_test_click(t,a,path_test_graph,"Return to overview")
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    list:=&v.lists[.Warnings]
    testing.expect_value(t,string(list.filter.bytes[:list.filter.length]),"two_callers")
    testing.expect(t,list.filter.group==.File && list.open[{.File,"calls.odin"}] && list.count==1)
    testing.expect(t,selected==v.item && choice==v.path_choice && v.path_step>=0 && !list.selected_hidden)
}

@test
memory_filter_reveals_selected_row_beyond_first_screen :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_individual/project"); defer path_test_close(a)
    draw:=proc(a:^Editor) { memory_overview_panel(a,{0,0,1100,300}) }
    path_test_click(t,a,draw,"Procedures (")
    v:=&a.cleanup_review; list:=&v.lists[.Procedures]
    if !testing.expect(t,len(list.rows)>5) { return }
    last:=list.rows[len(list.rows)-1]
    path_test_click(t,a,draw,"Search procedures",true)
    ui.input_text(&a.ui,a.catalog.entries[v.overview.procedures[last.item].entry].name); ui.begin(&a.ui); draw(a); ui.end(&a.ui)
    path_test_click(t,a,draw,last.title,true)
    testing.expect_value(t,v.item,last.item)
    path_test_click(t,a,draw,"Clear",true)
    // The previously selected row should now be visible in the full list.
    ui.begin(&a.ui); draw(a); ui.end(&a.ui)
    path_test_click(t,a,draw,last.title,true)
    testing.expect(t,list.count==len(list.rows) && list.scroll>0)
}

@test
memory_filter_controls_preserve_choices_across_layouts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_overview"); defer path_test_close(a)
    f:=&a.cleanup_review.lists[.Warnings].filter
    a.ui.style.emphasis_font=ui.Font(EMPHASIS_FONT_TAG)
    draw_narrow :: proc(a:^Editor) {
        if a.popup==.MemoryFilterChoice { ui.capture_root(&a.ui,ui.get_container(&a.ui,popup_title(a.popup))) }
        memory_overview_panel(a,{0,0,225,720})
        popup_ui(a,800,740)
    }
    filter_test_type(t,a,"Search warnings","State")
    path_test_click(t,a,path_test_overview,"Trace incomplete",true)
    path_test_click(t,a,path_test_overview,"Package",true)
    testing.expect_value(t,f.group,.Package)
    ui.input_key_down(&a.ui,.RIGHT); ui.input_key_up(&a.ui,.RIGHT)
    ui.begin(&a.ui); path_test_overview(a); ui.end(&a.ui)
    testing.expect_value(t,f.group,.File)

    path_test_click(t,a,draw_narrow,"File",true)
    if !testing.expect_value(t,a.popup,Popup.MemoryFilterChoice) { return }
    path_test_click(t,a,draw_narrow,"Finding kind",true)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect_value(t,f.group,.Kind)

    path_test_click(t,a,draw_narrow,"Finding kind",true)
    if !testing.expect_value(t,a.popup,Popup.MemoryFilterChoice) { return }
    ui.input_mouse_down(&a.ui,6,6,.LEFT); ui.input_mouse_up(&a.ui,6,6,.LEFT)
    ui.begin(&a.ui); draw_narrow(a); ui.end(&a.ui)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect_value(t,f.group,.Kind)
    testing.expect_value(t,f.trace,.Incomplete)

    path_test_click(t,a,draw_narrow,"Trace incomplete",true)
    if !testing.expect_value(t,a.popup,Popup.MemoryFilterChoice) { return }
    testing.expect_value(t,a.cleanup_review.filter_menu.choice,.Evidence)
    path_test_click(t,a,draw_narrow,"Reaches its end",true)
    testing.expect_value(t,a.popup,Popup.None)
    testing.expect_value(t,f.trace,.Complete)
    testing.expect_value(t,f.group,.Kind)
    testing.expect_value(t,string(f.bytes[:f.length]),"State")

    path_test_click(t,a,path_test_overview,"None",true)
    testing.expect_value(t,f.group,.List)
    testing.expect_value(t,f.trace,.Complete)
    selected_labels:=0
    for command in a.ui.commands {
        if label,ok:=command.variant.(ui.Command_Text); ok && label.color==a.ui.style.colors[.ON_ACCENT] &&
           (label.str=="None" || label.str=="Reaches its end") {
            testing.expect_value(t,label.font,a.ui.style.emphasis_font)
            selected_labels+=1
        }
    }
    testing.expect_value(t,selected_labels,2)

    areas:[2]ui.Rect
    for name,i in ([2]string{"Group by","Evidence"}) {
        for command in a.ui.commands {
            label,ok:=command.variant.(ui.Command_Text)
            if !ok || label.str!=name { continue }
            for item in a.ui.commands {
                fill,found:=item.variant.(ui.Command_Rect)
                if found && fill.color==a.ui.style.colors[.PANEL_BG] && fill.rect.h==26 &&
                   fill.rect.x>label.pos.x && label.pos.y>=fill.rect.y && label.pos.y<fill.rect.y+fill.rect.h {
                    areas[i]=fill.rect
                    break
                }
            }
        }
    }
    testing.expect(t,areas[0].w>0 && areas[0].x==areas[1].x && areas[0].w==areas[1].w,
                   "Grouping and evidence controls share both horizontal edges")
    for area in areas {
        outline_found:=false
        for command in a.ui.commands {
            if icon,ok:=command.variant.(ui.Command_Icon); ok && icon.id==.CHECK {
                testing.expect(t,!ui.contains(area,{icon.rect.x,icon.rect.y}),"Segmented selections use bevels in place of checkmarks")
            }
            edge,ok:=command.variant.(ui.Command_Rect)
            if ok && edge.rect=={area.x,area.y,area.w,1} {
                testing.expect_value(t,edge.color,a.ui.style.colors[.SPLITTER_LINE])
                outline_found=true
            }
        }
        testing.expect(t,outline_found,"The outline keeps the standard muted color after a click")
    }
}
