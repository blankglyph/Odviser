package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

map_test_panel :: proc(a:^Editor) { memory_map_panel(a,{0,0,1400,800}) }
map_test_tall_panel :: proc(a:^Editor) { memory_map_panel(a,{0,0,1600,1400}) }
map_test_details :: proc(a:^Editor) { memory_details_panel(a,{0,0,3200,900}) }
map_test_text :: proc(a:^Editor,needle:string,exact:=true) -> bool {
    for command in a.ui.commands {
        if text,ok:=command.variant.(ui.Command_Text); ok && (text.str==needle if exact else strings.contains(text.str,needle)) { return true }
    }
    return false
}

// Reconcile the map selections with the underlying allocation and store
// indexes, including memberships that occur under more than one allocator.
map_test_reconcile :: proc(t:^testing.T,a:^Editor) {
    v:=&a.cleanup_review; o:=&v.overview; v.page=.Map
    memory_map_build(a); m:=&v.map_model
    source_of:=make(map[int]int)
    for s,i in m.sources {
        if s.unresolved { source_of[-1]=i }
        for ai in s.allocators { source_of[ai]=i }
    }
    expected:=make(map[Memory_Outcome_Ref]Memory_Map_Pick)
    totals:[e.Memory_Fate]int
    for alloc,ai in o.allocations {
        for x,oi in alloc.outcomes {
            card,ok:=source_of[x.allocator]; testing.expect(t,ok)
            expected[{ai,oi}]={kind=.Edge,source=card,fate=x.fate}
            totals[x.fate]+=1
        }
    }
    for s,i in m.sources {
        memory_map_pick(a,{kind=.Source,source=i})
        refs:=memory_map_outcomes(m,v.map_pick)
        instances:=make(map[int]bool); sites:=make(map[e.Source_Location]bool); seen:=make(map[Memory_Outcome_Ref]bool)
        for ref in refs {
            testing.expect(t,ref in expected && expected[ref].source==i && ref not_in seen)
            seen[ref]=true; instances[ref.allocation]=true; sites[v.index.allocations[ref.allocation].site.source]=true
        }
        testing.expect(t,len(refs)==s.outcomes && len(instances)==s.instances && len(sites)==s.sites)
    }
    for fate in e.Memory_Fate {
        if totals[fate]==0 { continue }
        memory_map_pick(a,{kind=.Fate,fate=fate})
        refs:=memory_map_outcomes(m,v.map_pick)
        testing.expect(t,len(refs)==m.fates[fate] && len(refs)==totals[fate])
        for ref in refs { testing.expect_value(t,expected[ref].fate,fate) }
    }
    bucket_of:=make(map[int]int)
    for owner,i in m.owners {
        bucket:=owner.owner if i<MAP_OWNER_LIMIT else -1
        for si in o.owners[owner.owner].stores { bucket_of[si]=bucket }
        if bucket<0 && i!=MAP_OWNER_LIMIT { continue }
        p:=Memory_Map_Pick{kind=.Owner,owner=bucket} if bucket>=0 else Memory_Map_Pick{kind=.More_Owners}
        memory_map_pick(a,p)
        stores:=memory_map_stores(m,o,v.map_pick)
        testing.expect_value(t,len(stores),owner.stores if bucket>=0 else m.more_stores)
        for ref in stores { testing.expect(t,slice.contains(o.owners[ref.owner].stores[:],ref.store)) }
    }
    store_links:=make(map[[3]int]bool)
    for allocator,ai in o.allocators {
        for si in allocator.stores { store_links[{source_of[ai],bucket_of[si],si}]=true }
    }
    layout:=memory_map_layout(m,o,{0,0,1400,0})
    for edge in layout.edges {
        p:=edge.pick; memory_map_pick(a,p)
        testing.expect(t,v.page==.Map && v.map_pick==p)
        if p.kind==.Owner_Link {
            rows:=memory_map_stores(m,o,p)
            testing.expect_value(t,len(rows),edge.count)
            for ref in rows {
                key:=[3]int{p.source,p.owner,ref.store}
                testing.expect(t,key in store_links && slice.contains(o.owners[ref.owner].stores[:],ref.store))
                testing.expect(t,source_of[ref.allocator]==p.source && slice.contains(o.allocators[ref.allocator].stores[:],ref.store))
                delete_key(&store_links,key)
            }
        } else {
            refs:=memory_map_outcomes(m,p)
            testing.expect_value(t,len(refs),edge.count)
            for ref in refs { testing.expect(t,ref in expected && expected[ref]==p); delete_key(&expected,ref) }
        }
    }
    testing.expect(t,len(expected)==0 && len(store_links)==0)
}

@test
memory_map_opens_store_evidence_and_explains_units :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    map_test_reconcile(t,a)
    v:=&a.cleanup_review
    m:=&v.map_model
    testing.expect_value(t,memory_map_top_title(a,m,.Released),"Largest contributor · 2/6 (33.3%) · calls.remember")
    testing.expect_value(t,memory_map_share(1,10000),"1/10000 (<0.1%)")
    testing.expect_value(t,memory_map_share(9999,10000),"9999/10000 (>99.9%)")
    testing.expect(t,m.top[.Unreleased].ties>1 && strings.contains(memory_map_top_title(a,m,.Unreleased),"tied with"))
    testing.expect(t,strings.contains(memory_map_summary(m),"released 6/17 (35.3%)"))
    path_test_click(t,a,map_test_panel,"How to read the counts")
    for unit in ([]string{"Source site ·","Modeled instance ·","Outcome ·","Stop reason ·","Store ·"}) {
        testing.expect(t,map_test_text(a,unit,false))
    }
    path_test_click(t,a,map_test_panel,"How to read the counts")
    // Click the center of a rendered dashed link, then its first store.
    solid,dashed:=false,false; pos:ui.Vec2
    for cmd in a.ui.commands {
        if wire,ok:=cmd.variant.(ui.Command_Wire); ok {
            if !wire.dashed { solid=true; continue }
            mid:=memory_map_curve(wire.from,wire.to,0.5)
            if ui.contains(cmd.clip,{i32(mid.x),i32(mid.y)}) { pos={i32(mid.x),i32(mid.y)}; dashed=true }
        }
    }
    if !testing.expect(t,solid && dashed) { return }
    ui.input_mouse_down(&a.ui,pos.x,pos.y,.LEFT); ui.input_mouse_up(&a.ui,pos.x,pos.y,.LEFT)
    ui.begin(&a.ui); map_test_panel(a); ui.end(&a.ui)
    if !testing.expect(t,v.map_pick.kind==.Owner_Link) { return }
    stores:=memory_map_stores(&v.map_model,&v.overview,v.map_pick)
    if !testing.expect(t,len(stores)>0) { return }
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,fmt.tprintf("Indexed stores (%d)",len(stores))))
    first:=stores[0]
    path_test_click(t,a,map_test_details,fmt.tprintf("Via %s ·",memory_map_allocator_title(a,first.allocator)))
    testing.expect(t,v.path_choice.valid && v.path_choice.selection==e.Memory_Evidence_Selection{.Store,first.store,first.allocator})
    testing.expect_value(t,v.site,v.index.stores[first.store].site)
}

MAP_TEST_SOURCE :: #config(ODVISER_MAP_TEST_SOURCE,"")
when MAP_TEST_SOURCE!="" {
    @test
    memory_map_reconciles_read_only_reference :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=path_test_editor(MAP_TEST_SOURCE); defer path_test_close(a)
        map_test_reconcile(t,a)
        m:=&a.cleanup_review.map_model
        fmt.printf("Memory map: %s. %s.\n",memory_map_summary(m),memory_map_top_title(a,m,.Unreleased))
        fmt.printf("Remainder cards: %d owners, %d stores.\n",len(m.owners)-MAP_OWNER_LIMIT,m.more_stores)
    }
}

@test
memory_map_lifetime_matches_lifecycle_and_export :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    workspace:=report_test_workspace()
    a:=report_test_open("tests/fixtures/memory_allocator_lifetimes",workspace); defer report_test_close(a)
    v:=&a.cleanup_review; v.page=.Map
    ui.begin(&a.ui); map_test_panel(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"3  Reset traced") && map_test_text(a,"1  Conditional reset"))
    path_test_click(t,a,map_test_panel,"Temp-managed",true)
    path_test_click(t,a,map_test_details,"Conditional reset (1)")
    path_test_click(t,a,map_test_details,"lifetimes.temp_conditional")
    path,ok:=memory_lifecycle_path(a)
    if !testing.expect(t,ok && path.lifetime.state==.Conditional) { return }
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Conditional reset") && map_test_text(a,"free_all(a)",false))
    dir:=e.metadata_dir(workspace)
    if !testing.expect(t,memory_export(a,.Selected,.JSON) && memory_export(a,.Selected,.Markdown)) { return }
    selected:=report_test_json(t,e.join_path(dir,"memory-selected.json"))
    if !testing.expect(t,len(selected.paths)==1 && len(selected.allocator_lifetimes)==1) { return }
    p:=selected.paths[0]
    testing.expect_value(t,p.allocator_lifetime,memory_endpoint_title(path))
    if !testing.expect(t,p.reset_site>0 && p.reset_site<=len(selected.sites)) { return }
    site:=selected.sites[p.reset_site-1]
    testing.expect_value(t,site.expression,"free_all(a)")
    testing.expect_value(t,site.file,"lifetimes.odin")
    testing.expect_value(t,site.line,v.index.resets[path.lifetime.reset-1].site.source.line)
    md:=report_test_text(t,e.join_path(dir,"memory-selected.md"))
    testing.expect(t,strings.contains(md,"| Temp-managed | Conditional reset | 1 |") && strings.contains(md,"free_all(a)"))
    whole:=build_memory_report(a,.Overview); count:=0
    for group in whole.allocator_lifetimes { count+=group.outcomes }
    testing.expect_value(t,count,v.map_model.fates[.Temp]+v.map_model.fates[.Arena])
    path_test_click(t,a,map_test_details,"Search stopped early (1)")
    path_test_click(t,a,map_test_details,"lifetimes.shared_field   ·")
    partial:=build_memory_report(a,.Selected)
    if !testing.expect_value(t,len(partial.paths),1) { return }
    testing.expect_value(t,partial.paths[0].reset_site,0)
    testing.expect_value(t,partial.paths[0].allocator_lifetime,"Search stopped early")
    testing.expect_value(t,partial.paths[0].uncertainty,memory_path_end(.Shared_Storage))
}

@test
memory_map_counts_every_outcome_once :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review; o:=&v.overview
    memory_map_build(a); m:=&v.map_model
    outcomes:=0; by_fate:[e.Memory_Fate]int
    for allocation in o.allocations { for x in allocation.outcomes { outcomes+=1; by_fate[x.fate]+=1 } }
    testing.expect_value(t,m.total,outcomes)
    sources:[e.Memory_Fate]int; total:=0
    for s in m.sources {
        sum:=0
        for fate in e.Memory_Fate { sources[fate]+=len(s.refs[fate]); sum+=len(s.refs[fate]) }
        testing.expect_value(t,s.outcomes,sum); total+=s.outcomes
    }
    testing.expect_value(t,total,outcomes)
    for fate in e.Memory_Fate { testing.expect_value(t,m.fates[fate],by_fate[fate]); testing.expect_value(t,sources[fate],by_fate[fate]) }
    testing.expect(t,m.fates[.Released]>0 && m.fates[.Unreleased]>0)
    summary:=memory_map_summary(m)
    testing.expect(t,strings.contains(summary,"source site") && strings.contains(summary,"modeled instance") && strings.contains(summary,"static outcome"))

    // Each edge's midpoint selects that edge.
    l:=memory_map_layout(m,o,{0,0,1400,0})
    testing.expect(t,len(l.edges)>0)
    for edge in l.edges {
        mid:=memory_map_curve(edge.from,edge.to,0.5)
        pick,card:=memory_map_target(m,&l,{i32(mid.x),i32(mid.y)})
        testing.expect(t,!card && pick.kind!=.None)
        if pick!=edge.pick { // another edge crosses exactly here
            for other in l.edges { if other.pick==pick { testing.expect(t,memory_map_edge_distance(other,{f32(i32(mid.x)),f32(i32(mid.y))})<=memory_map_edge_distance(edge,{f32(i32(mid.x)),f32(i32(mid.y))})) } }
        }
    }
}

@test
memory_map_filters_details_and_returns_from_a_path :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    v:=&a.cleanup_review; v.page=.Map
    ui.begin(&a.ui); map_test_panel(a); ui.end(&a.ui)
    for needle in ([]string{"Map","Released","No release traced","context.allocator"}) {
        testing.expectf(t,map_test_text(a,needle),"Missing %s",needle)
    }
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Select a card or link on the map to inspect its outcome records or indexed stores."))

    // A fate lists one row per matching outcome.
    path_test_click(t,a,map_test_panel,"No release traced")
    testing.expect(t,v.map_pick.kind==.Fate && v.map_pick.fate==.Unreleased)
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Outcome records (",false))

    // A row on the map's list opens its lifecycle and a graph path that returns to the map.
    path_test_click(t,a,map_test_details,"leaked   ·")
    testing.expect(t,v.path_choice.valid)
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Lifecycle"))
    picked:=v.map_pick
    path_test_click(t,a,path_test_inspector,"Open procedure")
    testing.expect(t,a.tabs.items[a.tabs.active].path.page==.Map)
    v.page=.Overview; v.map_pick={}
    path_test_click(t,a,path_test_graph,"Return to overview")
    testing.expect(t,v.page==.Map && v.map_pick==picked)

    // An allocator card shows the allocator's own details.
    path_test_click(t,a,map_test_panel,"context.allocator")
    testing.expect(t,v.map_pick.kind==.Source && v.overview_section==.Allocators && v.item>=0)
    testing.expect_value(t,v.overview.allocators[v.item].kind,e.Memory_Allocator_Kind.Context)
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"instances",false) || map_test_text(a,"allocation site",false))

    // Empty canvas clears the selection.
    path_test_click(t,a,map_test_panel,"Solid line width counts outcomes",false)
    testing.expect(t,v.map_pick.kind==.Source) // the caption is outside the canvas
}

@test
memory_map_keeps_unresolved_allocators_separate :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    a:=path_test_editor("tests/fixtures/memory_call_fates",ready=false); defer path_test_close(a)
    v:=&a.cleanup_review
    mem.dynamic_arena_init(&v.index_arena)
    defer mem.dynamic_arena_destroy(&v.index_arena)
    v.index.allocations=make([dynamic]e.Cleanup_Allocation,2)
    v.overview.allocations=make([dynamic]e.Memory_Allocation,2)
    v.overview.allocators=make([dynamic]e.Memory_Allocator,MAP_SOURCE_LIMIT+2)
    outcomes:=&v.overview.allocations[0].outcomes
    for &source,allocator in v.overview.allocators {
        source.kind=.External; source.label=fmt.aprintf("pool_%d",allocator)
        outcome:=e.Memory_Outcome{allocator=allocator,fate=.Unresolved}
        append(outcomes,outcome,outcome)
    }
    append(outcomes,e.Memory_Outcome{allocator= -1,fate=.Unresolved})
    append(&v.overview.allocations[1].outcomes,e.Memory_Outcome{allocator= -1,fate=.Unresolved})
    v.index.stores=make([dynamic]e.Cleanup_Access,MAP_OWNER_LIMIT+2)
    for _,i in v.index.stores {
        owner:=e.Memory_Owner{label=fmt.aprintf("field_%d",i)}
        v.index.stores[i].site.text=fmt.aprintf("write_%d",i)
        append(&owner.stores,i)
        append(&v.overview.owners,owner)
        append(&v.overview.allocators[0].stores,i)
    }
    // Both grouped allocators reach one hidden owner's store. A different
    // allocator is the only origin for the other hidden owner's store.
    for i in MAP_SOURCE_LIMIT..<len(v.overview.allocators) { append(&v.overview.allocators[i].stores,MAP_OWNER_LIMIT) }
    memory_map_build(a)

    model:=&v.map_model
    if !testing.expect_value(t,len(model.sources),MAP_SOURCE_LIMIT+2) { return }
    grouped,unresolved:=model.sources[MAP_SOURCE_LIMIT],model.sources[MAP_SOURCE_LIMIT+1]
    testing.expect(t,grouped.other && !grouped.unresolved)
    testing.expect_value(t,len(grouped.allocators),2)
    testing.expect_value(t,len(grouped.refs[.Unresolved]),4)
    testing.expect(t,unresolved.unresolved && !unresolved.other)
    testing.expect_value(t,len(unresolved.allocators),0)
    testing.expect_value(t,len(unresolved.refs[.Unresolved]),2)
    testing.expect_value(t,grouped.instances,1)
    testing.expect_value(t,unresolved.instances,2)
    testing.expect_value(t,model.instances,2)
    testing.expect_value(t,model.sites,1)
    testing.expect_value(t,grouped.sites,1)
    v.page=.Map
    memory_map_pick(a,{kind=.Source,source=MAP_SOURCE_LIMIT+1})
    testing.expect(t,memory_map_shows_details(v),"Unknown allocator outcomes have their own details")
    for ref in memory_map_outcomes(model,v.map_pick) {
        testing.expect_value(t,v.overview.allocations[ref.allocation].outcomes[ref.outcome].allocator,-1)
    }
    memory_map_pick(a,{kind=.Source,source=MAP_SOURCE_LIMIT})
    testing.expect(t,v.page==.Map && v.map_pick.kind==.Source)
    testing.expect_value(t,len(memory_map_outcomes(model,v.map_pick)),4)
    memory_map_pick(a,{kind=.More_Owners})
    testing.expect(t,v.page==.Map && v.map_pick.kind==.More_Owners)
    stores:=memory_map_stores(model,&v.overview,v.map_pick)
    testing.expect_value(t,len(stores),2)
    for ref in stores { testing.expect(t,ref.owner>=MAP_OWNER_LIMIT) }
    memory_map_pick(a,{kind=.Owner_Link,source=MAP_SOURCE_LIMIT,owner= -1})
    link:=memory_map_stores(model,&v.overview,v.map_pick)
    if testing.expect_value(t,len(link),1) {
        testing.expect_value(t,link[0].store,MAP_OWNER_LIMIT)
        testing.expect(t,slice.contains(grouped.allocators[:],link[0].allocator))
    }
    map_test_reconcile(t,a)
    path_test_click(t,a,map_test_tall_panel,"2 other allocators",true)
    path_test_click(t,a,map_test_details,"Included allocators (2)")
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Outcome records (4)") && map_test_text(a,"pool_10 ·",false) && map_test_text(a,"pool_11 ·",false))
    testing.expect(t,map_test_text(a,"pool_10 · 2 outcomes") && map_test_text(a,"pool_11 · 2 outcomes"))
    testing.expect(t,!map_test_text(a,"pool_0 ·",false))
    path_test_click(t,a,map_test_tall_panel,"2 other fields and globals",true)
    ui.begin(&a.ui); map_test_details(a); ui.end(&a.ui)
    testing.expect(t,map_test_text(a,"Indexed stores (2)") && map_test_text(a,"write_6") && map_test_text(a,"write_7"))
    testing.expect(t,!map_test_text(a,"write_0"))
}
