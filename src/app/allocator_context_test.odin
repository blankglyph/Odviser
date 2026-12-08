package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

allocator_test_panel :: proc(a:^Editor) {
    if ui.begin_window(&a.ui,"Context test",{0,0,780,3400},{.NO_TITLE}) {
        call_path_header(a)
        inspector_contents(a,1600,3400)
        ui.end_window(&a.ui)
    }
}

@test
allocator_context_paths :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/allocator_context"); defer path_test_close(a)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    a.selection=make(map[e.Id]bool); a.graph_workspace=a.canvas
    a.project=e.new_project()
    entries:map[string]int
    for d,i in a.catalog.entries { if d.project_source { entries[d.name]=i } }
    original:=len(a.catalog.relations)
    for pair in ([][2]string{{"outer","use_storage"},{"other","use_storage"},{"defaults","use_storage"},{"launch","worker"}}) {
        q:=Call_Query{mode=.Between,allocators=pair[0]!="outer",origin=declaration_view_selection(&a.catalog.entries[entries[pair[0]]]),target=declaration_view_selection(&a.catalog.entries[entries[pair[1]]])}
        if !testing.expect(t,open_call_query(a,q) && a.call_map.found) { continue }
        if !q.allocators {
            select_call_site(a,a.view.links[0].id)
            before,_:=selected_call_site(a)
            testing.expect(t,memory_overview_click_text(a,allocator_test_panel,"Allocator context",true))
            after,_:=selected_call_site(a)
            if !testing.expect(t,a.call_query.allocators && after!=nil && before.source==after.source) { return }
        }
        testing.expect_value(t,len(a.catalog.relations),original)
        seen:=0
        for link in a.view.links {
            site:=a.call_map.sites[link.id]
            if site.caller!=entries[pair[0]] { continue }
            select_call_site(a,link.id)
            seen+=1
            frames,_:=allocator_selected_path(a)
            if !testing.expect_value(t,len(frames),a.call_map.hops+1) { continue }
            root,leaf:=frames[0],frames[len(frames)-1]
            testing.expect_value(t,leaf.hop.entry,entries[pair[1]])
            ui.begin(&a.ui); allocator_test_panel(a); ui.end(&a.ui)
            if pair[0]=="launch" {
                testing.expect(t,leaf.worker && leaf.temp.id in a.cleanup_review.index.thread_temps)
                testing.expect(t,leaf.temp.id!=root.temp.id && leaf.ambient.label=="Runtime heap")
                testing.expect(t,map_test_text(a,"Worker thread · worker",false))
                if testing.expect_value(t,len(leaf.lines),2) {
                    testing.expect_value(t,leaf.lines[0].origin.id,leaf.temp.id)
                    testing.expect(t,leaf.lines[1].matched && leaf.lines[1].origin.id==leaf.temp.id)
                }
                for l in root.lines { testing.expect(t,l.origin.id!=leaf.temp.id) }
                continue
            }
            ambient,stored:="separate","separate"
            if pair[0]=="outer" {
                ambient="second" if seen==1 else "first"
                stored="scratch" if seen==1 else "first"
                testing.expect_value(t,leaf.temp.label,"scratch")
                restored,temp_restored,reset,destroyed:=false,false,false,0
                for l in root.lines {
                    if l.event.kind==.Restore && l.origin.label=="first" { restored=true }
                    if l.event.kind==.Restore && l.origin.id==root.temp.id { temp_restored=true; testing.expect(t,reset) }
                    if l.matched && l.event.detail=="reset" { reset=l.origin.label=="scratch" }
                    if l.matched && l.event.detail=="destruction" { destroyed+=1 }
                }
                testing.expect(t,restored && temp_restored && reset && destroyed==3)
                // A downstream click must retain the chosen parallel edge.
                select_call_site(a,a.view.links[len(a.view.links)-1].id)
                again,_:=allocator_selected_path(a)
                testing.expect_value(t,again[1].hop.call,frames[1].hop.call)
            } else if pair[0]=="defaults" {
                ambient="local"; stored="local"
                testing.expect(t,map_test_text(a,"Default argument · pool",false))
            }
            testing.expect_value(t,leaf.ambient.label,ambient)
            testing.expect(t,map_test_text(a,"Explicit pool takes precedence",false))
            testing.expect(t,map_test_text(a,"Growth of data",false))
            explicit,grew:=false,false
            for l in leaf.lines {
                if l.event.kind==.Explicit { explicit=l.origin.label==stored && l.event.detail=="pool" }
                if l.event.kind==.Growth {
                    grew=l.origin.label==stored && strings.contains(l.backing.text,"make(")
                    if seen==2 { testing.expect(t,l.origin.id!=leaf.temp.id) }
                }
            }
            testing.expect(t,explicit && grew)
        }
        testing.expect_value(t,seen,2 if pair[0]=="outer" else 1)
    }
    incoming:=Call_Query{mode=.Incoming,allocators=true,origin=declaration_view_selection(&a.catalog.entries[entries["relay"]])}
    if !testing.expect(t,open_call_query(a,incoming)) { return }
    testing.expect_value(t,len(a.view.links),3)
    sources:map[string]bool
    for link in a.view.links {
        select_call_site(a,link.id)
        frames,_:=allocator_selected_path(a)
        if !testing.expect_value(t,len(frames),2) { continue }
        sources[frames[1].ambient.label]=true
        testing.expect_value(t,frames[1].hop.entry,entries["relay"])
    }
    testing.expect(t,sources["first"] && sources["second"] && sources["separate"])
}
