package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

// Exercise the production budget without building millions of graph nodes.
// Each of 2,000 seeds contributes itself plus every node in the shared
// chain. Isolated objects pad the queue by exactly the requested amount.
// The only compatible receiver arrives on the very last item.
when #config(ODVISER_TEST_POINTS_LIMIT,false) {
    @test
    memory_points_exact_boundary :: proc(t:^testing.T) {
        // The first three runs straddle the old fixed frontier. The other
        // three straddle the new frontier with exactly 6M +/- 1 dense facts.
        for trial in 0..<6 {
            delta:=trial%3-1
            dense:=trial>=3
            exhausted:=dense && delta>0
            arena:mem.Dynamic_Arena
            mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
            context.allocator=mem.dynamic_arena_allocator(&arena)
            idx:=e.Cleanup_Index{forward={allocator=context.allocator},backward={allocator=context.allocator}}
            b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator,work=context.allocator}
            count :: 2000
            depth:=e.CLEANUP_POINTS_LIMIT/count-(1 if dense else 2)
            for id in 1..=count { idx.objects[id]="Other" }
            idx.objects[count]="Target"
            idx.next=count
            padding:=65_536 if dense else count+delta
            for _ in 0..<padding { idx.objects[e.cleanup_id(&idx)]="Padding" }
            if dense {
                for n in ([2]int{1000,1000+delta}) {
                    sink:=e.cleanup_id(&idx)
                    for id in 1..=n { e.cleanup_link(&idx,id,sink) }
                }
            }
            first:=e.cleanup_id(&idx)
            for id in 1..=count { e.cleanup_link(&idx,id,first) }
            tail:=first
            for _ in 1..<depth {
                next:=e.cleanup_id(&idx); e.cleanup_link(&idx,tail,next); tail=next
            }
            read:=e.cleanup_id(&idx)
            idx.field_slot[read]=e.cleanup_id(&idx)
            append(&idx.fields,{base=tail,node=read,record="Target",name="value"})
            e.cleanup_solve_fields(&b)
            testing.expect_value(t,idx.points_limited,exhausted)
            testing.expect_value(t,idx.fallback[read],exhausted)
            input:=e.cleanup_edges(idx.backward,read)
            testing.expect_value(t,len(input.arcs),1)
            if len(input.arcs)==1 {
                source:=e.cleanup_at(input,0).to
                testing.expect_value(t,source==idx.field_slot[read],exhausted)
                if !exhausted { testing.expect_value(t,source,idx.names["@2000.value"]) }
            }
        }
    }
}

// The direct scan is the reference for the indexed projection. In
// particular, container contents are not direct receiver alternatives.
@test
memory_field_receiver_projection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:e.Cleanup_Index
    b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator}
    pass:=e.Cleanup_Field_Pass{builder=&b}
    for id in 1..=30 { idx.objects[id]="Cell" }
    for n in 0..=32 {
        for variant in 0..<4 {
            actual:=100+n*4+variant
            facts:[dynamic]int
            for id in 1..=n {
                layer:=2 if variant==1 && id!=1 || variant==2 && id!=32 || variant==3 else 1
                append(&facts,e.cleanup_fact(id,layer))
            }
            pass.points[actual]=facts
            for limited in ([]bool{false,true}) {
                idx.points_limited=limited
                for fallback in ([]bool{false,true}) {
                    idx.fallback[actual]=fallback
                    for object in ([]int{1,2,29,31,32,33}) {
                        matched,other:=false,false
                        open:=limited || fallback
                        for fact in facts {
                            if fact%e.CLEANUP_LAYERS!=1 { continue }
                            id:=e.cleanup_fact_value(fact)
                            if id==object { matched=true }
                            else if id in idx.objects { other=true }
                            else { open=true }
                        }
                        excluded,ambiguous:=e.cleanup_field_match(&pass,actual,object)
                        testing.expect_value(t,excluded,other && !matched && !open)
                        if !excluded { testing.expect_value(t,ambiguous,open || !matched || other) }
                    }
                }
            }
        }
    }
    testing.expect_value(t,len(pass.receivers),17*4)
}
