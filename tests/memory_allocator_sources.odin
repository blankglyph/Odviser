#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
memory_allocator_arguments_and_deferred_exits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/allocator_sources"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    testing.expect(t,!o.limited)
    caller:="Caller-supplied allocator · unindexed.source · defaults to context.allocator"
    want:=map[string][]string{
        "formatted scratch"={"context.temp_allocator"}, "formatted ordinary"={"context.allocator"},
        "formatted printed_allocator"={"context.allocator"},
        "formatted explicit"={"context.allocator"}, "format_many strings.clone"={"context.allocator","context.temp_allocator"},
        "fetch new"={"context.temp_allocator"}, "record_error fmt.aprintf"={"context.allocator","context.temp_allocator"},
        "choose_exit first"={"context.allocator"}, "choose_exit second"={"context.allocator"},
        "leaf new"={caller}, "required new"={"Caller-supplied allocator · required.source"},
        "from_opaque new"={"Opaque · opaque.get"},
    }
    for site,i in idx.allocations {
        key:=fmt.tprintf("%s %s",c.entries[site.site.entry].name,site.site.label)
        groups:[dynamic]string
        for group in o.allocators { for ai in group.allocations { if ai==i { append(&groups,group.label) } } }
        expected,listed:=want[key]; testing.expectf(t,listed,"Unexpected allocation %s",key)
        if listed { slice.sort(groups[:]); memory_overview_expect(t,groups[:],expected); delete_key(&want,key) }
        if key=="choose_exit first" { testing.expect_value(t,o.allocations[i].fate,e.Memory_Fate.Possibly_Released) }
        if key=="choose_exit second" { testing.expect_value(t,o.allocations[i].fate,e.Memory_Fate.Unreleased) }
        if key=="format_many strings.clone" {
            for x in o.allocations[i].outcomes {
                binding:=e.memory_outcome_site(&idx,i,x)
                testing.expect_value(t,binding.label,"b" if o.allocators[x.allocator].kind==.Temp else "a")
            }
        }
    }
    testing.expectf(t,len(want)==0,"Missing allocations %v",want)
    evidence:[dynamic]string
    for call,targets in idx.call_targets {
        site:=idx.call_sites[call]; name:=c.entries[site.entry].name
        for target in targets {
            if c.entries[target].name!="record_error" { continue }
            condition:=e.cleanup_guard_parameter(&idx,&c,site)
            if condition=="" { condition="unconditional" if site.guard==e.GUARD_TRUE else "conditional" }
            allocator:="temp" if strings.contains(site.text,"context.temp_allocator") else "context"
            if name=="leave_loop" { name=e.cat(name," ",e.memory_iteration_title(&idx,site)) }
            append(&evidence,fmt.aprintf("%s %s %s",name,allocator,condition))
        }
    }
    slice.sort(evidence[:])
    memory_overview_expect(t,evidence[:],{"adjust_outer temp fail","later_registration context !fail",
        "leave_loop iteration 1 context conditional","leave_loop iteration 1 temp conditional",
        "leave_loop iteration 2 context conditional","leave_loop iteration 2 temp conditional",
        "leave_loop iteration 3+ context conditional","leave_loop iteration 3+ temp conditional","short_return temp conditional","transaction context !fail","transaction temp fail"})
    for w in o.warnings {
        if w.kind==.Unreleased { testing.expect(t,c.entries[w.site.entry].name!="required" && c.entries[w.site.entry].name!="leaf") }
    }
    with_calls:=e.build_cleanup_index(&c,true); scoped:=e.memory_overview(&with_calls,&c)
    found:=false
    for site,i in with_calls.allocations {
        if c.entries[site.site.entry].name!="leaf" { continue }
        testing.expect_value(t,scoped.allocations[i].allocators,bit_set[e.Memory_Allocator_Kind]{.Temp}); found=true
    }
    testing.expect(t,found)
    bare:=e.build_catalog(c.root,&e.Config{})
    bare_idx:=e.build_cleanup_index(&bare); bare_overview:=e.memory_overview(&bare_idx,&bare)
    formats:=0
    for site,i in bare_idx.allocations {
        if bare.entries[site.site.entry].name!="formatted" { continue }
        kind:=e.Memory_Allocator_Kind.Temp if site.site.label=="scratch" else e.Memory_Allocator_Kind.Context
        testing.expect_value(t,bare_overview.allocations[i].allocators,bit_set[e.Memory_Allocator_Kind]{kind}); formats+=1
    }
    testing.expect_value(t,formats,4)
}
