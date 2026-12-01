package acceptance

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
review_arena_cleanup_across_files :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/cleanup_review")
    catalog:=e.build_catalog(root,&e.Config{})
    idx:=e.build_cleanup_index(&catalog)
    testing.expect_value(t,len(idx.resets),7)
    all:=e.build_cleanup_index(&catalog,true)
    testing.expect_value(t,len(all.resets),8)
    for reset,index in idx.resets {
        findings:=e.cleanup_findings(&idx,index)
        groups:[e.Cleanup_Kind][dynamic]string
        for item in findings.items {
            append(&groups[item.kind],item.site.label)
            file:=catalog.entries[item.site.entry].file
            testing.expect_value(t,file.src[item.site.source.offset:item.site.source.end_offset],item.site.text)
        }
        if catalog.entries[reset.site.entry].name=="review" {
            testing.expect_value(t,len(groups[.Allocation]),3)
            testing.expect_value(t,len(groups[.At_Reset]),3)
            testing.expect_value(t,len(groups[.External_Store]),1)
            testing.expect_value(t,len(groups[.Unknown_Call]),1)
            testing.expect_value(t,len(groups[.Later_Read]),1)
            for label in groups[.At_Reset] { testing.expectf(t,label=="local" || label=="alias" || label=="dropped","Unexpected binding %s",label) }
            for label in groups[.Later_Read] { testing.expect_value(t,label,"c.stored") }
            for label in groups[.Unknown_Call] { testing.expect_value(t,label,"alias") }
            for item in findings.items {
                if item.kind!=.Allocation { continue }
                filtered:=e.cleanup_findings(&idx,index,item.allocation)
                for related in filtered.items {
                    if related.allocation>=0 { continue }
                    stored:=item.site.label=="cache.stored"
                    testing.expect_value(t,stored,related.kind==.External_Store || related.kind==.Later_Read)
                }
            }
        } else if catalog.entries[reset.site.entry].name=="fixed_arena" {
            testing.expect_value(t,reset.site.label,"context.allocator")
            testing.expect_value(t,len(groups[.Later_Read]),1)
            testing.expect_value(t,len(groups[.Allocation]),1)
        } else if catalog.entries[reset.site.entry].name=="reset_pool" {
            testing.expect_value(t,len(groups[.Allocation]),1)
            testing.expect_value(t,len(groups[.Caller_Binding]),1)
            testing.expect_value(t,len(groups[.Caller_Read]),1)
            for kind in ([]e.Cleanup_Kind{.Allocation,.Caller_Binding,.Caller_Read}) {
                for name in groups[kind] { testing.expect_value(t,name,"before") }
            }
        } else if catalog.entries[reset.site.entry].name=="rebuild" {
            testing.expect_value(t,len(groups[.Prior_Allocation]),1)
            testing.expect_value(t,len(groups[.Prior_Store]),1)
            testing.expect_value(t,len(groups[.Later_Read]),1)
            testing.expect_value(t,len(groups[.At_Reset]),0)
        } else if reset.site.deferred {
            testing.expect_value(t,len(groups[.Allocation]),1)
            if len(groups[.Allocation])>0 { testing.expect_value(t,groups[.Allocation][0],"b") }
            testing.expect_value(t,len(groups[.Later_Read]),0)
        } else if reset.site.path==0 {
            testing.expect_value(t,len(groups[.Allocation]),1)
            if len(groups[.Allocation])>0 { testing.expect_value(t,groups[.Allocation][0],"a") }
        } else {
            testing.expect_value(t,len(findings.items),0)
        }
        testing.expect(t,strings.contains(reset.site.text,"free_all") || strings.contains(reset.site.text,"dynamic_arena_reset"))
    }
}

// Deep chains, recursion and exponentially many call paths are complete
// results, and a helper's memory returns only through the call that passed
// the reset arena in.
@test
review_arena_cleanup_through_deep_and_branching_calls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/cleanup_depth"),&e.Config{})
    idx:=e.build_cleanup_index(&catalog)
    testing.expect_value(t,len(idx.resets),1)
    if len(idx.resets)!=1 { return }
    findings:=e.cleanup_findings(&idx,0)
    testing.expect(t,!findings.limited)
    allocations,bindings,reads:[dynamic]string
    for item in findings.items {
        #partial switch item.kind {
        case .Allocation: append(&allocations,catalog.entries[item.site.entry].name)
        case .At_Reset: append(&bindings,item.site.label)
        case .Later_Read: append(&reads,item.site.label)
        }
    }
    slice.sort(allocations[:]); slice.sort(bindings[:]); slice.sort(reads[:])
    testing.expectf(t,slice.equal(allocations[:],[]string{"countdown","fan_16","level_12","wrap_inner"}),"allocations %v",allocations)
    testing.expectf(t,slice.equal(bindings[:],[]string{"deep","fanned","looped","mine"}),"bindings %v",bindings)
    testing.expectf(t,slice.equal(reads[:],[]string{"deep","fanned","looped","mine"}),"reads %v",reads)
    overview:=e.memory_overview(&idx,&catalog)
    testing.expect(t,!overview.limited)
}
