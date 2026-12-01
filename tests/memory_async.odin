#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
async_lifetimes_match_the_payload_launch_and_completion :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_async"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&idx,&catalog)
    lookup:=e.memory_evidence_index(&idx,&overview)
    states:map[string]bit_set[e.Memory_Async_State]
    allocations:map[string]int
    levels:map[string]bit_set[e.Memory_Evidence_Kind]
    repeated:map[int]e.Memory_Async_State
    visits:map[string]e.Memory_Async_State
    last:map[string]bool
    for row,i in overview.async_lifetimes {
        name:=catalog.entries[row.handoff.entry].name
        states[name]+={row.state}
        testing.expectf(t,!row.limited,"%s reached a bound",name)
        trace:=e.memory_evidence(&lookup,{.Async,i,0})
        testing.expect_value(t,len(trace.steps),len(row.steps))
        testing.expect_value(t,trace.call,row.call)
        if row.state==.Overlap { testing.expect(t,trace.possible && trace.stop==.Async_Order) }
        completion,retirement:=-1,-1
        for step,j in trace.steps {
            levels[name]+={step.kind}
            if step.kind==.Allocation { allocations[name]+=1 }
            if step.kind==.Completion && completion<0 { completion=j }
            if step.kind==.Release || step.kind==.Reset || step.kind==.Scope_End { retirement=j }
        }
        if row.state==.Completed && retirement>=0 { testing.expectf(t,completion>=0 && completion<retirement,"%s lost completion ordering",name) }
        if name=="launch" && row.caller!=0 {
            repeated[row.caller]=row.state
            want:=e.Memory_Async_State.Completed if strings.contains(idx.call_sites[row.caller].text,"left") else .Overlap
            testing.expect_value(t,row.state,want)
        }
        if name=="many" { visits[e.memory_iteration_title(&idx,row.handoff)]=row.state }
        if name=="join_last" && row.state==.Overlap { last[e.memory_iteration_title(&idx,row.handoff)]=true }
        if name=="copied" && row.allocation>=0 { testing.expect_value(t,idx.allocations[row.allocation].site.label,"copy") }
        if name=="shallow" && row.state==.Overlap { testing.expect(t,row.member=="ptr" && idx.allocations[row.allocation].site.label=="p") }
        if name=="finish_in_helper" {
            testing.expect(t,completion>=0 && retirement>completion &&
                catalog.entries[row.steps[completion].site.entry].name=="wait_and_free" &&
                catalog.entries[row.steps[retirement].site.entry].name=="wait_and_free")
        }
        if name=="shared_context" && row.state==.Overlap {
            testing.expect(t,row.allocator>=0 && overview.allocators[row.allocator].kind==.Arena)
            testing.expect_value(t,catalog.entries[idx.allocations[row.allocation].site.entry].name,"temp_worker")
        }
    }
    expected:=map[string]bit_set[e.Memory_Async_State]{
        "before_join"={.Overlap},"after_join"={.Completed},"after_destroy"={.Completed},"free_first"={.Retired_Before_Handoff},
        "outlives_scope"={.Overlap},"stack_joined"={.Completed},"sdl_register"={.Open,.Overlap},"copied"={.Completed},
        "many"={.Overlap,.Completed},"if_done"={.Completed},"unchecked_done"={.Overlap,.Completed},
        "conditional_join"={.Overlap,.Completed},"cancel_request"={.Overlap},"remove_watch"={.Overlap},
        "wait_in_helper"={.Completed},"failed_launch"={.Completed},"reset_while_running"={.Overlap},
        "local_temp"={.Completed},"shared_context"={.Completed,.Overlap},"reset_in_helper"={.Overlap},
        "join_both"={.Completed},"nested_context"={.Completed,.Overlap},"chosen_handle"={.Completed},"interior"={.Overlap},"finish_in_helper"={.Completed},"detached_join"={.Overlap},"skipped_access"={.Completed},"shallow"={.Completed,.Overlap},"copied_record"={.Completed},"copied_scalar"={.Completed},
        "failed_watch"={.Open},"result_cookie"={.Overlap},"released_twice"={.Released_Twice},
    }
    for name,want in expected { testing.expectf(t,states[name]==want,"%s: got %v, expected %v",name,states[name],want) }
    testing.expect(t,len(repeated)==2 && len(visits)==2 && visits["iteration 1"]==.Completed && visits["iteration 2"]==.Overlap)
    testing.expect(t,last["iteration 1"] && last["iteration 3+"])
    testing.expect(t,.Scope_End in levels["outlives_scope"] && .Use in levels["outlives_scope"])
    testing.expect(t,.Cancellation in levels["remove_watch"] && .Completion not_in levels["remove_watch"])
    testing.expect(t,.Cancellation in levels["cancel_request"] && .Completion_Check in levels["unchecked_done"])
    testing.expect(t,.Reset in levels["shared_context"] && .Reset not_in levels["local_temp"])
    testing.expect(t,.Invalid_Wait in levels["detached_join"] && .Completion not_in levels["detached_join"])
    testing.expect(t,.Payload_Copy in levels["copied_scalar"] && .Payload_Copy in levels["shallow"])
    testing.expect_value(t,allocations["copied"],1)
    testing.expect_value(t,allocations["copied_record"],0)
    testing.expect_value(t,allocations["copied_scalar"],0)
    for warning,i in overview.warnings {
        if warning.kind!=.Async_Lifetime { continue }
        row:=overview.async_lifetimes[warning.async_row]
        testing.expect(t,row.state!=.Open && row.state!=.Completed)
        trace:=e.memory_evidence(&lookup,{.Warning,i,0})
        testing.expect_value(t,len(trace.steps),len(row.steps))
        for step,j in trace.steps { testing.expect_value(t,step,row.steps[j]) }
    }
}
