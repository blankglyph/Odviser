package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"

@test
memory_partial_scope_and_reset :: proc(t:^testing.T) {
    a:Editor
    v:=&a.cleanup_review
    path:=e.Memory_Evidence{selection={.Outcome,0,0},fate=.Released,stop=.Complete}
    testing.expect_value(t,memory_assessment(v,path),"Release established on this path")
    path.fate=.Possibly_Released
    testing.expect_value(t,memory_assessment(v,path),"Possible hazard")
    path.stop=.Opaque_Call
    testing.expect_value(t,memory_assessment(v,path),"Unknown or unsupported")
    v.overview.interrupted=true
    testing.expect_value(t,memory_assessment(v,path),"Analysis interrupted")
    v.overview.interrupted=false
    v.scope.projection.incomplete=true
    testing.expect_value(t,memory_assessment(v,path),"Incomplete analysis")
    testing.expect(t,memory_has_limits(v))
    v.invalidation.result.limited=true
    testing.expect(t,strings.contains(memory_invalidation_verdict(&a),"Incomplete"))
}

@test
memory_precision_across_views :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_precision")
    defer path_test_close(a)
    v:=&a.cleanup_review
    o:=&v.overview
    report:=build_memory_report(a,.Overview)
    for alloc,i in v.index.allocations {
        entry:=alloc.site.entry
        name:=a.catalog.entries[entry].name
        if name!="first_append" && name!="depth_three" && name!="opaque_depth" { continue }
        expected:=e.Memory_Fate.Possibly_Released if name=="opaque_depth" else e.Memory_Fate.Released
        testing.expect_value(t,o.allocations[i].fate,expected)
        in_proc,in_map,in_report:=false,false,false
        for p in o.procedures {
            if p.entry==entry { for ai in p.allocations { if ai==i { in_proc=true } } }
        }
        for ref in memory_map_outcomes(&v.map_model,{kind=.Fate,fate=expected}) {
            if ref.allocation==i && ref.outcome==0 { in_map=true }
        }
        for path in report.paths {
            if path.query.kind!=.Outcome || path.allocation_id!=i { continue }
            in_report=true
            testing.expect_value(t,path.fate,memory_fate_title(expected))
            testing.expect(t,path.allocation_site>0 && report.sites[path.allocation_site-1].offset==alloc.site.source.offset)
        }
        testing.expectf(t,in_proc && in_map && in_report,"%s procedure %v map %v report %v",name,in_proc,in_map,in_report)
    }
    v.scope.projection.incomplete=true
    limited:=build_memory_report(a,.Overview)
    testing.expect(t,limited.limits.overview)
    testing.expect(t,strings.contains(memory_report_markdown(&limited),"Incomplete"))
}
