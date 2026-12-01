package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
directed_paths_keep_distinct_sites_and_stop_at_unknown_targets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    project:=e.new_project()
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/call_paths"),&project.config)
    procs:=make(map[string]int)
    for &entry,i in catalog.entries {
        if e.call_path_procedure(&entry) {
            key:=entry.package_name if entry.name=="finish" else entry.name
            procs[key]=i
        }
    }
    if !testing.expect_value(t,len(procs),8) { return }
    literal:=e.call_path_map(&catalog,.Between,procs["main.unused"],procs["right"],{})
    testing.expect(t,literal.found && literal.hops==1)
    route:=e.call_path_map(&catalog,.Between,procs["main"],procs["left"],{depth=1})
    testing.expect(t,route.found && route.hops==3)
    testing.expect_value(t,len(route.graph.nodes),5)
    testing.expect_value(t,len(route.graph.links),5)
    step_sites:[dynamic]e.Source_Location
    for link in route.graph.links {
        site:=route.sites[link.id]
        caller:=&catalog.entries[site.caller]
        relation:=&catalog.relations[site.relation]
        location:=relation.source
        from,to:=e.node_by_id(&route.graph,link.from_node),e.node_by_id(&route.graph,link.to_node)
        testing.expect(t,from.callee==caller.key && caller.source.file==location.file)
        text:=caller.file.src[location.offset:location.end_offset]
        switch text {
        case "dispatch(left.finish)": testing.expect_value(t,to.callee,catalog.entries[procs["dispatch"]].key)
        case "step()": append(&step_sites,location)
        case "left.finish()": testing.expect_value(t,to.callee,catalog.entries[procs["left"]].key)
        case "callback()": testing.expect(t,relation.unresolved && link.broken && to.callee=="" && to.type_name=="Unresolved call")
        case: testing.expectf(t,false,"Unexpected call on shortest route: %s",text)
        }
    }
    if testing.expect_value(t,len(step_sites),2) {
        testing.expect(t,step_sites[0].line==step_sites[1].line && step_sites[0].column!=step_sites[1].column && step_sites[0].offset!=step_sites[1].offset)
    }
    reverse:=e.call_path_map(&catalog,.Between,procs["left"],procs["main"],{})
    testing.expect(t,!reverse.found && len(reverse.graph.links)==0)
    blocked:=e.call_path_map(&catalog,.Between,procs["main"],procs["callback"],{})
    testing.expect(t,!blocked.found && len(blocked.graph.links)==2)
    for link in blocked.graph.links {
        to:=e.node_by_id(&blocked.graph,link.to_node)
        testing.expect(t,to.callee==catalog.entries[procs["dispatch"]].key || to.callee=="" && link.broken)
    }
    nested:=e.call_path_map(&catalog,.Between,procs["main"],procs["right"],{})
    testing.expect(t,nested.found && nested.hops==3,"A call inside a stored callback belongs to that callback's body.")
    identity:=e.call_path_map(&catalog,.Between,procs["dispatch"],procs["dispatch"],{})
    testing.expect(t,identity.found && identity.hops==0 && len(identity.graph.links)==1 && identity.graph.links[0].broken)
    incoming:=e.call_path_map(&catalog,.Incoming,procs["step"],-1,{})
    testing.expect_value(t,len(incoming.graph.links),3)
    for link in incoming.graph.links { testing.expect_value(t,link.to_node,incoming.graph.nodes[0].id) }
    outgoing:=e.call_path_map(&catalog,.Outgoing,procs["step"],-1,{})
    testing.expect(t,len(outgoing.graph.nodes)==3 && len(outgoing.graph.links)==2)
    for link in outgoing.graph.links { testing.expect_value(t,link.from_node,outgoing.graph.nodes[0].id) }
    recursive:=e.call_path_map(&catalog,.Outgoing,procs["detour"],-1,{})
    recursion_count:=0
    for link in recursive.graph.links {
        if link.from_node!=link.to_node { continue }
        recursion_count+=1
        site:=catalog.relations[recursive.sites[link.id].relation]
        testing.expect(t,link.broken && site.conditional && !site.unresolved)
    }
    testing.expect_value(t,recursion_count,1)
    catalog.entries[procs["step"]].test_file=true
    filtered:=e.call_path_map(&catalog,.Between,procs["main"],procs["left"],{})
    with_tests:=e.call_path_map(&catalog,.Between,procs["main"],procs["left"],{include_tests=true})
    testing.expect(t,!filtered.found && with_tests.found && with_tests.hops==3)
}
