package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

path_test_details :: proc(a:^Editor) { memory_details_panel(a,{0,0,1400,2200}) }
path_test_inspector :: proc(a:^Editor) { cleanup_evidence_inspector(a,2100,1300) }
path_test_graph :: proc(a:^Editor) { inspector(a,2100,1300) }

path_test_editor :: proc(fixture:string,ready:=true) -> ^Editor {
    a:=new(Editor); a.root=e.absolute_path(fixture); a.catalog=new(e.Catalog)
    a.catalog^=e.build_catalog(a.root,&e.Config{odin_root=ODIN_ROOT})
    a.right_width=550; a.canvas={0,0,1100,650}
    mem.dynamic_arena_init(&a.view_arena)
    ui.init(&a.ui,nil,nil)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    ensure_editor_tab(a); a.tabs.items[0].map_kind=.MemoryOverview
    if ready { await_memory_review(a) }
    return a
}
path_test_close :: proc(a:^Editor) {
    clear_editor_tabs(a); mem.dynamic_arena_destroy(&a.view_arena); ui.destroy(&a.ui)
}
path_test_overview :: proc(a:^Editor) { memory_overview_panel(a,{0,0,1400,2800}) }
path_test_click :: proc(t:^testing.T,a:^Editor,draw:proc(a:^Editor),label:string,exact:=false) {
    testing.expectf(t,memory_overview_click_text(a,draw,label,exact),"Could not click %s",label)
    service_editor_tab_request(a)
}
path_test_step :: proc(t:^testing.T,a:^Editor,procedure,text:string,kind:e.Memory_Evidence_Kind) {
    tab:=a.tabs.items[a.tabs.active]; v:=&a.cleanup_review
    if !testing.expect(t,memory_path_current(a,tab.path)) { return }
    path:=memory_selected_path(v,tab.path.choice)
    if !testing.expect(t,tab.path.step>=0 && tab.path.step<len(path.steps)) { return }
    step:=path.steps[tab.path.step]; node:=e.node_by_id(current_graph(a),a.selected)
    testing.expect_value(t,step.site.text,text); testing.expect_value(t,step.kind,kind)
    testing.expect_value(t,a.catalog.entries[step.site.entry].name,procedure)
    testing.expect_value(t,a.body_source,a.catalog.entries[step.site.entry].source)
    if !testing.expectf(t,node!=nil,"No highlighted node for %s in %s",text,procedure) { return }
    testing.expect(t,a.selection[node.id] && a.scope==node.scope)
    testing.expect_value(t,node.source.file,step.site.source.file)
    testing.expectf(t,node.source.offset<=step.site.source.offset && node.source.end_offset>=step.site.source.end_offset,
        "Selected %s at %d instead of %s",node.name,node.source.offset,text)
}
@test
memory_graph_opens_and_follows_the_selected_call :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"calls.two_callers")
    path_test_click(t,a,path_test_details,"freed   ·")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_callers","remember()",.Result)
    freed_tab:=a.tabs.active
    freed:=a.tabs.items[freed_tab].path
    for _ in 0..<2 { path_test_click(t,a,path_test_graph,"Previous step") }
    path_test_step(t,a,"remember",`strings.clone("result")`,.Allocation)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"two_callers","remember()",.Argument)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"remember",`strings.clone("result")`,.Allocation)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"remember",`return strings.clone("result")`,.Return)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"two_callers","remember()",.Result)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"two_callers","freed := remember()",.Assignment)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"two_callers","delete(freed)",.Release)
    path_test_click(t,a,path_test_graph,"Return to overview")
    v:=&a.cleanup_review
    testing.expect(t,cleanup_tab_active(a) && v.item==freed.item && v.path_choice==freed.choice && v.path_step==5)
    path_test_click(t,a,path_test_overview,"Warnings (")
    path_test_click(t,a,path_test_overview,"leaked   ·")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_callers","remember()",.Result)
    leak_tab:=a.tabs.active; leak:=a.tabs.items[leak_tab].path
    lost:=memory_selected_path(v,leak.choice); kept:=memory_selected_path(v,freed.choice)
    testing.expect(t,leak.choice.selection.kind==.Warning && lost.call!=kept.call && lost.allocation==kept.allocation && lost.allocator==kept.allocator)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"remember",`return strings.clone("result")`,.Return)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"remember",`strings.clone("result")`,.Allocation)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"two_callers","remember()",.Argument)
    switch_editor_tab(a,freed_tab); path_test_step(t,a,"two_callers","delete(freed)",.Release)
    switch_editor_tab(a,leak_tab); path_test_step(t,a,"two_callers","remember()",.Argument)
    for _ in 0..<4 { path_test_click(t,a,path_test_graph,"Next step") }
    path_test_step(t,a,"two_callers","leaked := remember()",.Assignment)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"two_callers","leaked",.Use)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"two_callers","leaked",.Drop)
    for s in lost.steps { testing.expect(t,s.kind!=.Release && !strings.contains(s.site.text,"freed")) }
    path_test_click(t,a,path_test_graph,"Return to overview")
    testing.expect(t,cleanup_tab_active(a) && v.overview_section==.Warnings && v.path_choice==leak.choice && v.path_step==6)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    testing.expect_value(t,a.tabs.active,leak_tab); path_test_step(t,a,"two_callers","leaked",.Drop)
}

@test
memory_graph_selects_field_callback_and_unknown_endpoints :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_release"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Owners (")
    path_test_click(t,a,path_test_overview,"Registry.title")
    path_test_click(t,a,path_test_details,"r.title",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"registry_add","r.title = strings.clone(name)",.Field_Store)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"registry_add","strings.clone(name)",.Allocation)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,".entries_partial")
    path_test_click(t,a,path_test_details,"kept.text",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"entries_partial",`kept.text = strings.clone("kept")`,.Field_Store)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"entries_partial","entry_free(kept)",.Argument)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"entry_free","delete(entry.text)",.Release)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"entries_partial","entry_free(kept)",.Argument)
    b:=path_test_editor("tests/fixtures/memory_evidence"); defer path_test_close(b)
    path_test_click(t,b,path_test_overview,"Owners (")
    path_test_click(t,b,path_test_overview,"Path_Owner.child",true)
    path_test_click(t,b,path_test_details,"owner.child",true)
    path_test_click(t,b,path_test_inspector,"Open procedure")
    path_test_step(t,b,"store_and_release","owner.child = make_pointer(context.allocator)",.Field_Store)
    path_test_click(t,b,path_test_graph,"Next step"); path_test_step(t,b,"store_and_release","dispose(owner.child)",.Argument)
    path_test_click(t,b,path_test_graph,"Next step"); path_test_step(t,b,"dispose","free(p)",.Release)
    path_test_click(t,b,path_test_graph,"Return to overview")
    path_test_click(t,b,path_test_overview,"Procedures (")
    path_test_click(t,b,path_test_overview,"paths.register")
    path_test_click(t,b,path_test_details,"p",true)
    path_test_click(t,b,path_test_inspector,"Open procedure")
    path_test_step(t,b,"register","new(int)",.Allocation)
    path_test_click(t,b,path_test_graph,"Next step"); path_test_click(t,b,path_test_graph,"Next step")
    path_test_step(t,b,"register","sdl.ShowSaveFileDialog(deliver, p, nil, nil, 0, nil)",.Callback)
    path_test_click(t,b,path_test_graph,"Next step"); path_test_step(t,b,"deliver","free(userdata)",.Release)
    path_test_click(t,b,path_test_graph,"Return to overview")
    path_test_click(t,b,path_test_overview,"paths.hand_off")
    path_test_click(t,b,path_test_details,"p",true)
    path_test_click(t,b,path_test_inspector,"Open procedure")
    for _ in 0..<3 { path_test_click(t,b,path_test_graph,"Next step") }
    path_test_step(t,b,"hand_off","consume(cookie, alias)",.Opaque_Call)
    link:=b.tabs.items[b.tabs.active].path; trace:=memory_selected_path(&b.cleanup_review,link.choice)
    testing.expect_value(t,trace.stop,e.Memory_Evidence_Stop.Opaque_Call)
    path_test_click(t,b,path_test_graph,"Next step"); testing.expect_value(t,b.tabs.items[b.tabs.active].path.step,link.step)
    seen:=false
    for c in b.ui.commands { if txt,ok:=c.variant.(ui.Command_Text); ok && strings.contains(txt.str,"unknown effects") { seen=true } }
    testing.expect(t,seen)
}

@test
memory_graph_restores_the_allocator_on_the_same_call :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review
    path_test_click(t,a,path_test_overview,"Allocators (")
    tabs:[2]int; traces:[2]e.Memory_Evidence
    for kind,i in ([2]e.Memory_Allocator_Kind{.Temp,.Context}) {
        path_test_click(t,a,path_test_overview,"thread-local temp arena" if kind==.Temp else "heap unless a caller")
        allocator:=v.item
        path_test_click(t,a,path_test_details,"p   ·   new in using_allocator",true)
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"ambiguous","using_allocator(allocator)",.Result)
        tabs[i]=a.tabs.active; link:=a.tabs.items[a.tabs.active].path
        traces[i]=memory_selected_path(v,link.choice)
        testing.expect_value(t,traces[i].allocator,allocator)
        testing.expect_value(t,v.overview.allocators[allocator].kind,kind)
        path_test_click(t,a,path_test_graph,"Return to overview")
        testing.expect(t,v.item==allocator && v.path_choice==link.choice)
    }
    testing.expect(t,tabs[0]!=tabs[1] && traces[0].call==traces[1].call && traces[0].allocator!=traces[1].allocator)
    switch_editor_tab(a,tabs[0])
    path_test_click(t,a,path_test_graph,"Return to overview")
    testing.expect_value(t,v.item,traces[0].allocator)
    invalidate_tab_catalogs(a); await_memory_review(a)
    testing.expect(t,!memory_path_current(a,a.tabs.items[tabs[0]].path))
}

@test
memory_graph_follows_the_release_and_read_in_sibling_calls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_baseline"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Warnings (")
    path_test_click(t,a,path_test_overview,"x.p^ is used after it is released")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"read_item","x.p^",.Use)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"sibling_calls","read_item(&x)",.Argument)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"dispose","free(x.p)",.Release)
    path_test_click(t,a,path_test_graph,"Previous step"); path_test_step(t,a,"sibling_calls","dispose(&x)",.Argument)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"dispose","free(x.p)",.Release)
}

@test
memory_graph_follows_owned_and_borrowed_record_copies :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_owned"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"memory_owned.copy_flag")
    path_test_click(t,a,path_test_details,"Borrowed · text (mine)")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"copy_flag","close(&copy)",.Argument)
    path_test_click(t,a,path_test_graph,"Previous step")
    path_test_step(t,a,"copy_flag","copy.mine = false",.Condition)
    path_test_click(t,a,path_test_graph,"Previous step")
    path_test_step(t,a,"copy_flag","copy := r",.Assignment)
    for _ in 0..<3 { path_test_click(t,a,path_test_graph,"Next step") }
    path_test_step(t,a,"close","r.mine",.Condition)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"close","r.mine",.Condition)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_details,"Owned · text (mine)")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"copy_flag","close(&r)",.Argument)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"close","r.mine",.Condition)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"close","delete(r.text)",.Release)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"memory_owned.conditional",true)
    path_test_click(t,a,path_test_details,"Conditional · text (mine)")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"conditional","close(&r)",.Argument)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"close","r.mine",.Condition)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"close","delete(r.text)",.Release)
    path:=memory_selected_path(&a.cleanup_review,a.tabs.items[a.tabs.active].path.choice)
    testing.expect(t,path.possible)
}

@test
memory_procedure_opens_literal_target_and_reports_opaque_registration :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_literals"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"literals.opaque_callback",true)
    path_test_click(t,a,path_test_details,"Callback invocation and userdata binding are unknown")
    path_test_click(t,a,path_test_details,"supplied callback literals.opaque_callback.proc@")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    found:=false
    for entry in a.catalog.entries {
        if entry.source!=a.body_source { continue }
        found=entry.nested_literal && strings.has_prefix(entry.name,"opaque_callback.proc@")
    }
    testing.expect(t,found)
}

@test
memory_graph_follows_async_handoff_access_and_completion :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_async"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    path_test_click(t,a,path_test_overview,"lifetime.after_join",true)
    path_test_click(t,a,path_test_details,"Completion established · read_item · p")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"after_join","thread.create_and_start_with_data(p,read_item)",.Thread)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"read_item","item^",.Use)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"after_join","thread.join(alias)",.Completion)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"after_join","free(p)",.Release)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"lifetime.outlives_scope",true)
    path_test_click(t,a,path_test_details,"Possible lifetime overlap · callback · cookie")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"outlives_scope","sdl.ShowSaveFileDialog(callback,alias,nil,nil,0,nil)",.Callback)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"callback","read_item(data)",.Argument)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"read_item","item^",.Use)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"Warnings (")
    path_test_click(t,a,path_test_overview,"Possible lifetime overlap · p")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"before_join","free(p)",.Release)
    path_test_click(t,a,path_test_graph,"Next step")
    path_test_step(t,a,"before_join","thread.join(t)",.Completion)
}

@test
memory_graph_follows_borrow_back_to_its_owner :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_borrows"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Borrows (")
    path_test_click(t,a,path_test_overview,"view[0] · Use after allocator reset",true)
    path_test_click(t,a,path_test_details,"Allocation · make([]int,3,allocator)",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"reset_view","make([]int,3,allocator)",.Allocation)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"reset_view","owner[1:]",.Backing_Borrow)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"reset_view","free_all(allocator)",.Reset)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"reset_view","view[0]",.Use)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"a[0] · Use after backing release",true)
    path_test_click(t,a,path_test_details,"Call argument · window(first)",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"returned_view","window(first)",.Argument)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"window","data[1:]",.Backing_Borrow)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"window","return data[1:]",.Return)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"returned_view","window(first)",.Result)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"returned_view","delete(first)",.Release)
    path_test_click(t,a,path_test_graph,"Next step"); path_test_step(t,a,"returned_view","a[0]",.Use)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_overview,"outside^ · Use after local storage ended",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"local_escape","outside^",.Use)
    path_test_click(t,a,path_test_graph,"Previous step")
    path_test_step(t,a,"local_escape","End of local storage",.Scope_End)
}
