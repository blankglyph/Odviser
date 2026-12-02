package acceptance

import "core:mem"
import "core:reflect"
import "core:testing"
import e "../src/engine"

@test
synchronous_release_order_follows_one_allocation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_order"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); overview:=e.memory_overview(&idx,&c)
    lookup:=e.memory_evidence_index(&idx,&overview)
    testing.expect_value(t,overview.order_limited,0)
    partial:=e.memory_overview(&idx,&c,order_budget=1)
    testing.expect(t,partial.order_limited>0)
    for w in partial.warnings { testing.expect(t,len(w.ordered_steps)==0) }
    counts:map[string]int
    for w,i in overview.warnings {
        if w.kind!=.Use_After_Free && w.kind!=.Double_Free { continue }
        path:=e.memory_evidence(&lookup,{.Warning,i,0})
        if !testing.expect(t,len(path.steps)>=4) { continue }
        testing.expect_value(t,path.stop,e.Memory_Evidence_Stop.Complete)
        testing.expect_value(t,path.allocation,w.allocation)
        testing.expect_value(t,path.allocator,w.allocator)
        testing.expect(t,w.allocator>=0)
        first,last:=path.steps[0],path.steps[len(path.steps)-1]
        if first.kind==.Argument {
            testing.expect_value(t,first.site.text,"inside_forward(true)")
            testing.expect_value(t,path.steps[1].site.text,"inside(flag)")
            first=path.steps[2]
        }
        testing.expect_value(t,first.kind,e.Memory_Evidence_Kind.Allocation)
        testing.expect_value(t,last.site.source,w.site.source)
        root:=c.entries[first.site.entry].name
        if first.call!=0 { root=c.entries[idx.call_sites[first.call].entry].name }
        if c.entries[first.site.entry].name=="inside" { root="call_inside" }
        counts[root]+=1
        release:=-1
        for step,k in path.steps {
            if step.kind==.Release && release<0 { release=k }
        }
        if !testing.expect(t,release>0 && release<len(path.steps)-1) { continue }
        prior:=path.steps[release]
        testing.expect_value(t,prior.site.source,w.related.source)
        if root=="allocator_calls" {
            testing.expect_value(t,prior.site.text,"free(p, a)")
            testing.expect_value(t,overview.allocators[w.allocator].kind,e.Memory_Allocator_Kind.Context)
            testing.expect_value(t,idx.call_sites[first.call].text,"fresh_in(heap)")
            testing.expect_value(t,idx.call_sites[last.call].text,"read_pointer(x)")
        } else {
            testing.expect_value(t,prior.site.text,"free(x.p)")
            testing.expect_value(t,c.entries[prior.site.entry].name,"dispose")
        }
        testing.expect(t,prior.call!=last.call)
        testing.expect_value(t,w.possible,root=="conditional" || root=="conditional_replacement" || root=="receiver_choice")
        testing.expect_value(t,path.possible,w.possible)
        testing.expect_value(t,w.kind,e.Memory_Warning_Kind.Double_Free if root=="double_sibling" else e.Memory_Warning_Kind.Use_After_Free)
        if root=="double_sibling" { testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Release) }
        else { testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Use) }
        switch root {
        case "nested_alias_result":
            want:=[]string{"fresh()", "alias := &x", "outer_dispose(alias)", "alias := x", "dispose(alias)", "free(x.p)", "outer_read(&x)", "get(x)", "return x.p", "read_pointer(p)", "p^"}
            at:=0
            for step in path.steps { if at<len(want) && step.site.text==want[at] { at+=1 } }
            testing.expect_value(t,at,len(want))
        case "sibling_calls":
            testing.expect_value(t,path.steps[release-1].site.text,"dispose(&x)")
            testing.expect_value(t,path.steps[release+1].site.text,"read_item(&x)")
            testing.expect_value(t,last.site.text,"x.p^")
            short:=e.memory_evidence(&lookup,{.Warning,i,0},2)
            testing.expect(t,len(short.steps)==2 && short.work==2 && short.stop==.Search_Limit)
        case "saved_alias":
            returned:=false
            for step in path.steps[:release] { if step.kind==.Return && step.site.text=="return x.p" { returned=true } }
            testing.expect(t,returned)
            testing.expect_value(t,last.site.text,"p^")
        case "double_sibling","conditional","conditional_replacement","enabled","receiver_choice","factory_receiver_again","allocator_calls","call_inside","deferred_factory","nested_same":
        case: testing.expectf(t,false,"unexpected %v in %s",w.kind,root)
        }
    }
    for root in ([]string{"sibling_calls","nested_alias_result","double_sibling","conditional","enabled","saved_alias","conditional_replacement","receiver_choice","factory_receiver_again","allocator_calls","call_inside","deferred_factory","nested_same"}) {
        testing.expectf(t,counts[root]==1,"%s: got %d hazard witnesses",root,counts[root])
    }
    for safe in ([]string{"reversed","different_receivers","replaced","replaced_in_helper","disabled","exclusive",
                          "different_instance","only_replacement_read","field_through_out","old_before_new","try_make","use_success","other_choice","factory_receivers","distinct_returned_values","pass_old_use_new","indirect_copies","nested_receivers"}) {
        testing.expect_value(t,counts[safe],0)
    }
}

@test
ordered_warning_batches_preserve_allocation_order_and_evidence :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_order"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); overview:=e.memory_overview(&idx,&c)
    ai:=-1
    for w in overview.warnings { if len(w.ordered_steps)>0 { ai=w.allocation; break } }
    if !testing.expect(t,ai>=0) { return }
    repeat :: proc(index:^e.Cleanup_Index,overview:^e.Memory_Overview,ai,count,budget:int) -> e.Memory_Overview {
        idx:=index^; o:=overview^
        idx.allocations=make([dynamic]e.Cleanup_Allocation,count)
        o.allocations=make([dynamic]e.Memory_Allocation,count)
        for i in 0..<count {
            idx.allocations[i]=index.allocations[ai]; o.allocations[i]=overview.allocations[ai]
            o.allocations[i].order_limited=false
        }
        o.order_limited=0
        o.warnings=make([dynamic]e.Memory_Warning)
        for w in overview.warnings { if len(w.ordered_steps)==0 { append(&o.warnings,w) } }
        first:=len(o.warnings)
        roles:=e.memory_allocation_roles(&idx,[]int{idx.allocations[0].value})
        e.memory_order_hazards(&idx,&o,context.allocator,budget,roles)
        return_rows:=make([dynamic]e.Memory_Warning)
        append(&return_rows,..o.warnings[first:]); o.warnings=return_rows
        return o
    }
    for budget in ([2]int{e.MEMORY_ORDER_WORK_LIMIT,1}) {
        one:=repeat(&idx,&overview,ai,1,budget)
        batch:=repeat(&idx,&overview,ai,128,budget)
        if budget==1 { testing.expect_value(t,one.order_limited,1) }
        else { testing.expect(t,len(one.warnings)>0) }
        testing.expect_value(t,batch.order_limited,128*one.order_limited)
        if !testing.expect_value(t,len(batch.warnings),128*len(one.warnings)) { continue }
        for a,i in batch.allocations {
            testing.expect_value(t,a.order_limited,one.allocations[0].order_limited)
            for expected,j in one.warnings {
                w:=batch.warnings[i*len(one.warnings)+j]
                testing.expect_value(t,w.allocation,i)
                w.allocation=0
                testing.expect(t,reflect.equal(w,expected,true))
            }
        }
    }
}
