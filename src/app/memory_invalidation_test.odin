package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"

invalidation_fixture_event :: proc(t:^testing.T,a:^Editor,procedure,text:string)->^e.Invalidation_Result {
    v:=&a.cleanup_review
    memory_invalidation_prepare(v)
    for event,i in v.invalidation.index.events {
        if a.catalog.entries[event.site.entry].name==procedure && event.site.text==text {
            memory_invalidation_select(v,i)
            return &v.invalidation.result
        }
    }
    testing.expectf(t,false,"Missing event %s in %s",text,procedure)
    return nil
}

invalidation_expect_use :: proc(t:^testing.T,b:e.Invalidation_Backing,name,use:string) {
    for ref in b.refs {
        if ref.site.label!=name { continue }
        if use=="" { testing.expect_value(t,len(ref.uses),0); return }
        if testing.expect_value(t,len(ref.uses),1) { testing.expect_value(t,ref.uses[0].text,use) }
        return
    }
    testing.expectf(t,false,"Missing reference %s",name)
}

@test
invalidation_event_references :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_invalidation"); defer path_test_close(a)
    v:=&a.cleanup_review
    result:=invalidation_fixture_event(t,a,"release_source","delete(storage)")
    if result==nil || !testing.expect_value(t,len(result.backings),1) { return }
    backing:=result.backings[0]
    testing.expect_value(t,backing.site.text,"make([]u8,8)")
    invalidation_expect_use(t,backing,"window","window[0]")
    invalidation_expect_use(t,backing,"holder.window","holder.window[0]")
    invalidation_expect_use(t,backing,"unused","")
    for r in backing.refs { testing.expect(t,r.site.label!="rebound" && r.site.label!="independent") }
    if testing.expect_value(t,len(backing.clones),1) {
        c:=backing.clones[0]
        testing.expect_value(t,c.site.text,"slice.clone(window)")
        testing.expect_value(t,c.use.text,"independent[0]")
        testing.expect_value(t,c.released.text,"delete(independent)")
        testing.expect(t,!c.shares_event)
    }

    result=invalidation_fixture_event(t,a,"resize_source","mem.resize_bytes(storage,32)")
    if result==nil || !testing.expect_value(t,len(result.backings),1) { return }
    event:=v.invalidation.index.events[v.invalidation.event]
    testing.expect(t,event.kind==.Move && event.possible)
    backing=result.backings[0]
    invalidation_expect_use(t,backing,"before","before[0]")
    for ref in backing.refs { testing.expect(t,ref.possible && ref.site.label!="resized") }
    if testing.expect_value(t,len(backing.clones),1) { testing.expect_value(t,backing.clones[0].use.text,"copy[0]") }

    result=invalidation_fixture_event(t,a,"reset_source","free_all(alloc)")
    if result==nil || !testing.expect_value(t,len(result.backings),2) { return }
    backing=result.backings[0]
    invalidation_expect_use(t,backing,"view","view[0]")
    if testing.expect_value(t,len(backing.clones),2) {
        testing.expect(t,!backing.clones[0].shares_event && backing.clones[1].shares_event)
        testing.expect_value(t,backing.clones[0].use.text,"separate[0]")
    }

    result=invalidation_fixture_event(t,a,"scope_source","End of local storage")
    if result==nil || !testing.expect_value(t,len(result.backings),1) { return }
    invalidation_expect_use(t,result.backings[0],"escaped","escaped^")

    result=invalidation_fixture_event(t,a,"retire","free_all(alloc)")
    if result==nil || !testing.expect_value(t,len(result.backings),1) { return }
    backing=result.backings[0]
    invalidation_expect_use(t,backing,"suffix","suffix[0]")
    invalidation_expect_use(t,backing,"unused","")
    if testing.expect_value(t,len(backing.clones),1) { testing.expect_value(t,backing.clones[0].use.text,"saved[0]") }

    result=invalidation_fixture_event(t,a,"choose_backing","delete(a)")
    if result==nil || !testing.expect_value(t,len(result.backings),1) { return }
    invalidation_expect_use(t,result.backings[0],"view","view[0]")
    invalidation_expect_use(t,result.backings[0],"unused","")
    for ref in result.backings[0].refs {
        if ref.site.label=="unused" { testing.expect(t,ref.possible && ref.site.text=="unused=a[1:]") }
    }
}

@test
borrows_search_group_and_open_invalidation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_invalidation"); defer path_test_close(a)
    v:=&a.cleanup_review
    path_test_click(t,a,path_test_overview,"Borrows (")
    list:=&v.lists[.Borrows]
    filter:=&list.filter
    filter_test_type(t,a,"Search backing, event or use site","release_source delete(storage) window[0]")
    for mode in borrow_group_modes[1:] {
        path_test_click(t,a,path_test_overview,memory_group_names[mode],true)
        testing.expect_value(t,filter.group,mode)
        if !testing.expect(t,len(list.hits)>0 && list.count==len(list.hits)) { return }
        for hit in list.hits {
            r:=list.rows[hit.row]
            testing.expect_value(t,hit.group,r.borrow_groups[int(mode)-int(Memory_Group.Backing)])
            testing.expect(t,strings.contains(hit.group,"release_source"))
            testing.expect(t,strings.contains(v.overview.borrows[r.item].use.text,"window[0]"))
        }
    }
    report:=build_memory_report(a,.Filtered)
    testing.expect_value(t,len(report.rows),list.count)
    testing.expect_value(t,report.group,Memory_Group.Use)
    path_test_click(t,a,path_test_overview,"None",true)
    path_test_click(t,a,path_test_overview,"window[0] · Use after backing release",true)
    path_test_click(t,a,path_test_details,"What becomes invalid here?",true)
    testing.expect_value(t,v.page,Memory_Page.Invalidation)
    testing.expect_value(t,v.invalidation.evidence.text,"delete(storage)")
    draw_details :: proc(a:^Editor) { memory_invalidation_details(a,{0,0,1400,1600}) }
    path_test_click(t,a,draw_details,"First traced later use · holder.window[0]",true)
    testing.expect_value(t,v.invalidation.evidence.text,"holder.window[0]")
    draw_events :: proc(a:^Editor) { memory_invalidation_panel(a,{0,0,1400,1600}) }
    path_test_click(t,a,draw_events,"Choose event",true)
    path_test_click(t,a,draw_events,"Potentially moving resize · mem.resize_bytes(storage,32)",true)
    testing.expect_value(t,v.invalidation.evidence.text,"mem.resize_bytes(storage,32)")
    path_test_click(t,a,draw_events,"Overview",true)
    path_test_click(t,a,path_test_details,"Release · delete(storage)",true)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_click(t,a,path_test_graph,"What becomes invalid here?",true)
    testing.expect(t,cleanup_tab_active(a) && v.page==.Invalidation)
    testing.expect_value(t,v.invalidation.evidence.text,"delete(storage)")
}

