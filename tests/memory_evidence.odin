#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_allocator_lifetime_uses_the_selected_reset_witness :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_allocator_lifetimes"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c); lookup:=e.memory_evidence_index(&idx,&o)
    Expected :: struct { fate:e.Memory_Fate, state:e.Memory_Lifetime_State, operation:string }
    expected:=map[string]Expected{
        "shared_field"={.Temp,.Incomplete,""},
        "temp_deferred"={.Temp,.Traced,"free_all(context.temp_allocator)"},
        "temp_enabled"={.Temp,.Traced,"free_all(a)"},
        "temp_conditional"={.Temp,.Conditional,"free_all(a)"},
        "temp_disabled"={.Temp,.No_Match,""},
        "same_branch"={.Temp,.Traced,"free_all(context.temp_allocator)"},
        "arena_destroyed"={.Arena,.Traced,"mem.dynamic_arena_destroy(d)"},
        "arena_individual_attempt"={.Arena,.No_Match,""},
        "individual_release"={.Released,.None,""},
    }
    for allocation,i in o.allocations {
        name:=c.entries[idx.allocations[i].site.entry].name
        want,known:=expected[name]
        if !testing.expectf(t,known && len(allocation.outcomes)==1,"Unexpected allocation in %s",name) { continue }
        delete_key(&expected,name)
        x:=allocation.outcomes[0]; selection:=e.Memory_Evidence_Selection{.Outcome,i,0}
        path:=e.memory_evidence(&lookup,selection)
        testing.expect_value(t,x.fate,want.fate)
        testing.expect_value(t,x.lifetime,path.lifetime)
        testing.expect_value(t,path.lifetime.state,want.state)
        if want.operation!="" {
            if !testing.expect(t,path.lifetime.reset>0) { continue }
            site:=idx.resets[path.lifetime.reset-1].site
            testing.expect_value(t,site.text,want.operation)
            testing.expect_value(t,path.steps[len(path.steps)-1].site.source,site.source)
        } else { testing.expect_value(t,path.lifetime.reset,0) }
        if name=="shared_field" { testing.expect_value(t,path.lifetime.stop,e.Memory_Evidence_Stop.Shared_Storage) }
        if name=="temp_deferred" {
            partial:=e.memory_evidence(&lookup,selection,limit=0)
            testing.expect_value(t,partial.lifetime,e.Memory_Lifetime_Evidence{.Incomplete,0,.Search_Limit})
        }
        if name=="temp_disabled" {
            idx.reset_flow_limited=true
            partial:=e.memory_evidence(&lookup,selection)
            idx.reset_flow_limited=false
            testing.expect_value(t,partial.lifetime,e.Memory_Lifetime_Evidence{.Incomplete,0,.Search_Limit})
        }
    }
    testing.expect_value(t,len(expected),0)
}

evidence_expect :: proc(t:^testing.T,r:e.Memory_Evidence,want:[]string) {
    if !testing.expect_value(t,len(r.steps),len(want)) {
        for s in r.steps { fmt.println(s.kind,s.site.text) }
        return
    }
    for s,i in r.steps { testing.expect_value(t,fmt.tprintf("%v %s",s.kind,s.site.text),want[i]) }
}
@test
memory_evidence_matches_selected_caller_and_allocator :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_call_fates"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c); lookup:=e.memory_evidence_index(&idx,&o)
    checked:=0; alternatives:map[e.Memory_Allocator_Kind]e.Cleanup_Predicate
    for a,ai in o.allocations { for x,oi in a.outcomes {
        receiver:=e.memory_outcome_site(&idx,ai,x)
        name:=c.entries[receiver.entry].name
        if name!="two_callers" && name!="two_allocators" && name!="nested" && name!="ambiguous" { continue }
        r:=e.memory_evidence(&lookup,{.Outcome,ai,oi})
        testing.expect_value(t,r.call,x.call); testing.expect_value(t,r.allocator,x.allocator)
        testing.expect_value(t,r.fate,x.fate)
        returned:=false
        for step in r.steps {
            testing.expect(t,step.site.source.file!="")
            if step.kind==.Result && step.call==x.call {
                returned=true; testing.expect_value(t,step.site.source,receiver.source)
            }
            if step.site.entry==receiver.entry && (step.kind==.Result || step.kind==.Argument) {
                testing.expect_value(t,step.call,x.call)
            }
            if step.kind==.Condition && name=="ambiguous" {
                testing.expect_value(t,step.site.text,"flag")
                alternatives[o.allocators[x.allocator].kind]=step.site.guard
            }
            if x.fate!=.Released { testing.expect(t,step.kind!=.Release) }
        }
        testing.expect(t,returned)
        last:=r.steps[len(r.steps)-1]
        #partial switch x.fate {
        case .Released:
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Complete)
            testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Release)
            testing.expect_value(t,last.site.text,"delete(freed)" if name=="two_callers" else "delete(owned)")
        case .Unreleased:
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.No_Release_Observed)
            testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Drop)
            testing.expect_value(t,last.site.text,receiver.label)
        case .Temp:
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Allocator_Managed)
            testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Allocator_Lifetime)
        case: testing.expect(t,false)
        }
        checked+=1
    } }
    testing.expect_value(t,checked,8)
    testing.expect_value(t,len(alternatives),2)
    testing.expect(t,alternatives[.Temp]!=e.GUARD_UNKNOWN && alternatives[.Temp]== -alternatives[.Context])
    warned:=0
    for w,i in o.warnings {
        if w.kind!=.Unreleased || c.entries[w.site.entry].name!="two_callers" { continue }
        r:=e.memory_evidence(&lookup,{.Warning,i,0})
        testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.No_Release_Observed)
        testing.expect_value(t,idx.call_sites[r.call].source,w.site.source)
        for s in r.steps { testing.expect(t,s.kind!=.Release && s.site.label!="freed") }
        warned+=1
    }
    testing.expect_value(t,warned,1)
}

@test
memory_evidence_follows_storage_and_ends_at_supported_sites :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_evidence"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c); lookup:=e.memory_evidence_index(&idx,&o)
    checked:=0
    for a,ai in idx.allocations {
        r:=e.memory_evidence(&lookup,{.Outcome,ai,0})
        switch c.entries[a.site.entry].name {
        case "hand_off":
            evidence_expect(t,r,{"Allocation new(int)","Assignment p := new(int)","Assignment alias := p","Opaque_Call consume(cookie, alias)"})
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Opaque_Call)
            tiny:=e.memory_evidence(&lookup,{.Outcome,ai,0},1)
            testing.expect_value(t,tiny.stop,e.Memory_Evidence_Stop.Search_Limit)
            testing.expect(t,tiny.work<=1 && len(tiny.steps)>0 && tiny.steps[0].kind==.Allocation)
        case "container":
            if a.site.text!="new(int)" { continue }
            evidence_expect(t,r,{"Allocation new(int)","Assignment p := new(int)","Container_Store append(&items, p)","Element items[0]","Assignment owned := items[0]","Release free(owned)"})
        case "register":
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Complete)
            steps:=r.steps[:]; testing.expect(t,len(steps)>=3)
            transfer,release:=steps[len(steps)-2],steps[len(steps)-1]
            testing.expect_value(t,transfer.kind,e.Memory_Evidence_Kind.Callback)
            testing.expect(t,transfer.call!=0 && transfer.call==release.call)
            testing.expect_value(t,c.entries[release.site.entry].name,"deliver")
            testing.expect_value(t,release.site.text,"free(userdata)")
        case "scratch":
            evidence_expect(t,r,{"Allocation new(int, context.temp_allocator)","Assignment p := new(int, context.temp_allocator)","Use p","Reset free_all(context.temp_allocator)"})
        case "reset_before":
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Allocator_Managed)
            for s in r.steps { testing.expect(t,s.kind!=.Reset) }
        case "reset_through":
            evidence_expect(t,r,{"Allocation new(int, context.temp_allocator)","Assignment p := new(int, context.temp_allocator)","Use p","Argument reset_if(context.temp_allocator, true)","Reset free_all(a)"})
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Complete)
        case "unused_result":
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.No_Release_Observed)
            evidence_expect(t,r,{"Allocation new(int)","Assignment unused := new(int)","Drop unused := new(int)"})
        case: continue
        }
        checked+=1
    }
    for w,i in o.warnings {
        if w.kind==.Double_Free {
            r:=e.memory_evidence(&lookup,{.Warning,i,0})
            evidence_expect(t,r,{"Allocation new(int)","Assignment p := new(int)","Argument dispose(p)","Release free(p)","Argument dispose(p)","Release free(p)"})
            if len(r.steps)==6 { testing.expect(t,r.steps[3].call!=r.steps[5].call) }
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Complete)
            checked+=1
        }
        if w.kind!=.Use_After_Free { continue }
        r:=e.memory_evidence(&lookup,{.Warning,i,0})
        testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Complete)
        if c.entries[w.site.entry].name=="use_when" {
            evidence_expect(t,r,{"Allocation new(int)","Assignment bad := new(int)","Argument use_when(bad, true)","Release free(p)","Use p"})
            testing.expect_value(t,idx.call_sites[r.call].text,"use_when(bad, true)")
            testing.expect_value(t,r.steps[len(r.steps)-1].call,r.call)
        } else if c.entries[w.site.entry].name=="mixed_warning" {
            if testing.expect(t,r.allocator>=0) { testing.expect_value(t,o.allocators[r.allocator].kind,e.Memory_Allocator_Kind.Context) }
            testing.expect_value(t,r.fate,e.Memory_Fate.Released)
            testing.expect_value(t,idx.call_sites[r.call].text,"make_pointer(context.allocator)")
            for s in r.steps { testing.expect(t,s.site.text!="make_pointer(context.temp_allocator)") }
        } else if c.entries[w.site.entry].name=="double_wrapper" {
            testing.expectf(t,false,"passing p to its second free should be reported as Double_Free")
        } else if w.possible {
            evidence_expect(t,r,{"Allocation new(int)","Assignment p := new(int)","Argument release_when(p, flag)","Release free(p)","Use p"})
            testing.expect(t,r.possible && r.steps[3].site.guard!=e.GUARD_TRUE)
        } else {
            evidence_expect(t,r,{"Allocation new(int)","Assignment p := new(int)","Backing_Borrow alias := p","Release free(p)","Use alias^"})
        }
        checked+=1
    }
    testing.expect_value(t,checked,12)
    invalid:=e.memory_evidence(&lookup,{.Outcome,-1,0})
    testing.expect_value(t,invalid.stop,e.Memory_Evidence_Stop.Invalid_Selection)
}

@test
memory_evidence_uses_the_destroyed_object_field :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_release"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c); lookup:=e.memory_evidence_index(&idx,&o)
    checked:=0
    for a,i in idx.allocations {
        if c.entries[a.site.entry].name!="entries_partial" { continue }
        r:=e.memory_evidence(&lookup,{.Outcome,i,0})
        switch a.site.label {
        case "kept.text":
            evidence_expect(t,r,{"Allocation strings.clone(\"kept\")","Field_Store kept.text = strings.clone(\"kept\")","Argument entry_free(kept)","Release delete(entry.text)"})
        case "dropped.text":
            testing.expect_value(t,r.fate,e.Memory_Fate.Unreleased)
            testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Shared_Storage)
            testing.expect_value(t,r.steps[len(r.steps)-1].site.label,"dropped.text")
            for s in r.steps { testing.expect(t,s.kind!=.Release && s.site.text!="entry_free(kept)") }
        case: continue
        }
        checked+=1
    }
    testing.expect_value(t,checked,2)
}

@test
memory_evidence_store_respects_nested_work_budget :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_call_fates"),&e.Config{odin_root=ODIN_ROOT})
    index:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&index,&catalog)
    lookup:=e.memory_evidence_index(&index,&overview)
    for store,i in index.stores {
        if store.site.text!="h.data = using_allocator(context.temp_allocator)" { continue }
        selection:=e.Memory_Evidence_Selection{.Store,i,-1}
        full:=e.memory_evidence(&lookup,selection)
        testing.expect(t,full.stop!=.Search_Limit && len(full.steps)>1,"A normal budget still traces the store")
        phase_limit :: 32
        limited:=e.memory_evidence(&lookup,selection,phase_limit)
        testing.expect_value(t,limited.stop,e.Memory_Evidence_Stop.Search_Limit)
        testing.expectf(t,limited.work<=2*phase_limit,"Nested searches used %d units with %d available",limited.work,2*phase_limit)
        return
    }
    testing.expect(t,false,"The fixture must contain the temporary allocator store")
}

@test
parallel_lifetimes_match_individual_evidence :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_allocator_lifetimes"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    // Repeat the independent selections to cross the worker threshold.
    count:=0
    for &allocation in o.allocations {
        if len(allocation.outcomes)!=1 || !e.memory_managed_fate(allocation.outcomes[0].fate) { continue }
        item:=allocation.outcomes[0]; item.lifetime={}
        allocation.outcomes[0]=item
        for _ in 1..<8 { append(&allocation.outcomes,item) }
        count+=8
    }
    testing.expect(t,count>=32)
    e.memory_collect_allocator_lifetimes(&idx,&o)
    lookup:=e.memory_evidence_index(&idx,&o)
    for allocation,i in o.allocations {
        for item,j in allocation.outcomes {
            if !e.memory_managed_fate(item.fate) { continue }
            path:=e.memory_evidence(&lookup,{.Outcome,i,j})
            testing.expect_value(t,item.lifetime,path.lifetime)
            delete(path.steps)
        }
    }
}

@test
memory_evidence_preserves_first_parent_across_collisions_and_growth :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    q:e.Evidence_Search
    a:=e.Evidence_Key{fact=16,guard=e.GUARD_TRUE}
    b:=a; b.entry=1; b.order=1<<17
    testing.expect(t,e.evidence_hash(a)==e.evidence_hash(b))
    for pass in 0..<2 {
        e.evidence_clear(&q.queue)
        e.evidence_enqueue(&q,a,-1)
        e.evidence_enqueue(&q,b,0)
        for i in 1..=2048 {
            key:=a; key.frame=i
            e.evidence_enqueue(&q,key,1)
            key.guard=e.GUARD_UNKNOWN
            e.evidence_enqueue(&q,key,1)
        }
        e.evidence_enqueue(&q,a,1)
        e.evidence_enqueue(&q,b,-1)
        if testing.expect_value(t,len(q.nodes),4098) {
            testing.expect(t,q.nodes[0].key==a && q.nodes[0].parent== -1)
            testing.expect(t,q.nodes[1].key==b && q.nodes[1].parent==0)
        }
    }
}
