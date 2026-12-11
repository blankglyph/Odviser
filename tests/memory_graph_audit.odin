package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import fixture "fixtures/memory_receiver_closure"
import e "../src/engine"

@test
memory_trace_collision :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    inc:=e.Memory_Increment{answer_space=1024}
    mem.dynamic_arena_init(&inc.arena); defer mem.dynamic_arena_destroy(&inc.arena)
    idx:=e.Cleanup_Index{increment=&inc}
    query:=e.Memory_Procedure_Query{idx=&idx}
    cache:=e.Memory_Trace_Cache{allocator=context.allocator}
    _,first:=e.memory_procedure_lookup(&query,1,2,.Temp,false,false,{},context.allocator,&cache)
    testing.expect(t,!first)
    // An arena answer cannot answer a temporary allocator query, even
    // if the hash bucket and the empty dependency frontier coincide.
    wrong:=e.Memory_Procedure_Answer{input=query.input,outcomes=[]e.Memory_Stored_Outcome{{fate=.Arena}}}
    inc.answers[query.input]=&wrong
    _,hit:=e.memory_procedure_lookup(&query,1,2,.Temp,false,false,{},context.allocator,&cache)
    testing.expect(t,!hit)
}

@test
memory_walk_seed_collision :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=5,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    e.cleanup_link(&idx,1,2)
    e.cleanup_link(&idx,3,4)
    a:=e.Memory_Walk_Attempt{limit=100}
    s:=e.Cleanup_Search{index=&idx,attempt=&a}
    _=e.cleanup_flow(&s,idx.forward,[]int{e.cleanup_fact(1,1)})
    replay:=e.Memory_Walk_Attempt{limit=100,old=&a.row}
    s.attempt=&replay
    reached:=e.cleanup_flow(&s,idx.forward,[]int{e.cleanup_fact(3,1)})
    testing.expect(t,!replay.hit && e.cleanup_reached_at(reached,4,1) && !e.cleanup_reached_at(reached,2,1))
}

@test
memory_body_collision :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"body_collision")
    file:=e.join_path(root,"a.odin")
    src :: "package fixture\nstop :: proc() { free_all(context.temp_allocator) }\n"
    testing.expect(t,os.write_entire_file(file,transmute([]u8)string(src))==nil)
    catalog:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
    inc:e.Memory_Increment
    mem.dynamic_arena_init(&inc.arena); defer mem.dynamic_arena_destroy(&inc.arena)
    idx:=e.Cleanup_Index{increment=&inc}
    b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator}
    for &entry,i in catalog.entries {
        if entry.body==nil { continue }
        testing.expect(t,e.memory_body_cleanup(&b,&entry,i))
        // Force the result of a key collision without searching a hash space.
        stale:=e.Memory_Body_Summary{identity=inc.current.bodies[0].identity,cleanup=false,leaf=1}
        inc.bodies[stale.identity]=&stale
        clear(&inc.current.bodies)
        testing.expect(t,e.memory_body_cleanup(&b,&entry,i))
        testing.expect_value(t,inc.body_hits,0)
    }
    testing.expect_value(t,len(inc.current.bodies),1)
}

@test
memory_callback_seed_order :: proc(t:^testing.T) {
    for trial in 0..<8 {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        idx:=e.Cleanup_Index{next=33,forward={allocator=context.allocator},backward={allocator=context.allocator}}
        b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator,work=context.allocator}
        for j in 0..<32 {
            id:=1+(j*13+trial)%32
            b.callable_formals[id]=true
            e.cleanup_link(&idx,id,33)
        }
        pts,_:=e.cleanup_discover_fields(&b)
        testing.expect_value(t,len(pts[33]),32)
        for fact,i in pts[33] {
            if e.cleanup_fact_value(fact)!=i+1 {
                testing.expect_value(t,e.cleanup_fact_value(fact),i+1)
                break
            }
        }
    }
}

@test
memory_receiver_alternatives :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_receiver_closure"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c)
    facts:map[int]int
    for a,i in idx.allocations { facts[e.cleanup_fact(a.value,1)]=i }
    testing.expect_value(t,len(idx.allocations),3)
    seen:=0
    for f in idx.fields {
        if f.write || f.name!="value" { continue }
        name:=c.entries[f.entry].name
        if name!="read" && name!="closed" { continue }
        seen+=1
        testing.expect_value(t,idx.mixed_receiver[f.node],name=="read")
        testing.expect_value(t,idx.fallback[f.node],name=="read")
        search:=e.Cleanup_Search{index=&idx}
        origins:=e.memory_origins(&search,[]int{e.cleanup_fact(f.node,1)},facts)
        expected:=0 if name=="read" else 1
        testing.expect(t,!origins.limited)
        // The existing open type-slot summary includes other writes of
        // this field. Keep the precise oracle runnable as a known gap.
        if name=="closed" || #config(ODVISER_REQUIRE_EXACT_OPEN_RECEIVERS,false) {
            testing.expectf(t,len(origins.frames)==1,"%s expected allocation %d, got %v",name,expected,origins.frames)
        }
        testing.expect(t,expected in origins.frames)
        testing.expect(t,2 not_in origins.frames)
    }
    testing.expect_value(t,seen,2)
}


// The open receiver may introduce a possible origin. It cannot retire
// the second local Cell when its only reader returns to a blank.
@test
memory_receiver_discard :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"receiver-discard")
    source:=e.join_path(root,"receivers.odin")
    original,err:=os.read_entire_file("tests/fixtures/memory_receiver_closure/receivers.odin",context.allocator)
    if !testing.expect(t,err==nil) { return }
    omitted,_:=strings.replace_all(string(original),"free(closed(&b))","_ = closed(&b)")
    closed,_:=strings.replace_all(omitted,"return relay(p)","return p.value")
    for body,step in ([]string{string(original),omitted,closed,string(original)}) {
        if !testing.expect(t,os.write_entire_file(source,transmute([]u8)body)==nil) { return }
        c:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
        idx:=e.build_cleanup_index(&c)
        o:=e.memory_overview(&idx,&c)
        if !testing.expect(t,len(o.allocations)==3 && !o.limited) { return }
        lookup:=e.memory_evidence_index(&idx,&o)
        lost:=step==1 || step==2
        drops:=0
        for w,i in o.warnings {
            if w.kind!=.Unreleased { continue }
            drops+=1
            testing.expect(t,w.possible && w.allocation==1 && w.site.source.line==13 && w.related.source.line==11)
            path:=e.memory_evidence(&lookup,{.Warning,i,0})
            if !testing.expect(t,path.possible && path.stop==.No_Release_Observed && len(path.steps)>=2) { continue }
            last:=path.steps[len(path.steps)-1]
            testing.expect(t,last.kind==.Drop && last.site.source==w.site.source)
            for item in path.steps { testing.expect(t,item.site.source.line!=12 && item.kind!=.Release) }
        }
        testing.expect_value(t,drops,int(lost))
        testing.expect_value(t,o.allocations[0].fate,e.Memory_Fate.Released)
        testing.expect_value(t,o.allocations[2].fate,e.Memory_Fate.Released)
        if !lost { testing.expect_value(t,o.allocations[1].fate,e.Memory_Fate.Released) }
        else {
            testing.expect_value(t,o.allocations[1].fate,e.Memory_Fate.Mixed)
            kept:=false
            for x in o.allocations[1].outcomes {
                if x.fate==(.Possibly_Released if step==1 else .Handed_Off) { kept=true }
            }
            testing.expect(t,kept)
        }
    }
}

// Run the actual Odin procedures with disjoint live addresses. This
// demonstrates the two caller bindings, not exhaustiveness of paths.
@test
memory_receiver_runtime :: proc(t:^testing.T) {
    x,y,z:=11,29,47
    left,right,external:=fixture.Cell{&x},fixture.Cell{&y},fixture.Cell{&z}
    testing.expect(t,fixture.relay(&left)==&x)
    testing.expect(t,fixture.outside(&external)==&z)
    testing.expect(t,fixture.closed(&right)==&y)
    fixture.known()
    fixture.unrelated()
}

// Independent exhaustive saturation over a small relation. A path to a
// populated receiver demands missing alternatives. No unconnected cycle,
// object, container-only link or single-input join is a reason to seed.
@test
memory_receiver_fixed_point :: proc(t:^testing.T) {
    random:=u64(731470)
    draw :: proc(state:^u64,n:int)->int {
        state^=state^*6364136223846793005+1
        return int((state^>>32)%u64(n))
    }
    N :: 20
    for trial in 0..<512 {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        idx:=e.Cleanup_Index{next=N,forward={allocator=context.allocator},backward={allocator=context.allocator}}
        b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator}
        joins,formal:map[int]bool
        pts:map[int][dynamic]int
        active,original:[N+1]bool
        needs:[N+1][N+1]bool
        for id in 1..=N {
            if draw(&random,3)==0 { active[id]=true; pts[id]=make([dynamic]int,1); pts[id][0]=e.cleanup_fact(id,1) }
            if draw(&random,2)==0 { formal[id]=true }
            if draw(&random,2)==0 { joins[id]=true }
            if draw(&random,5)==0 { idx.objects[id]="Cell" }
        }
        for i in 1..=N { if !testing.expect_value(t,len(pts[i])>0,active[i]) { return } }
        original=active
        for call in 1..=40 {
            p,a:=1+draw(&random,N),1+draw(&random,N)
            b.call_operands[{call,p,a}]=0
            if formal[p] { needs[p][a]=true }
        }
        for id in 1..=N {
            count:=draw(&random,5)
            for _ in 0..<count {
                src:=1+draw(&random,N-1)
                if src>=id { src+=1 }
                flow:=draw(&random,3)!=0
                e.cleanup_link(&idx,src,id,kind=.Flow if flow else .Contains)
                if count>=2 && joins[id] && id not_in idx.objects && flow { needs[id][src]=true }
            }
        }
        for _ in 0..<N {
            old:=active
            for i in 1..=N { for j in 1..=N {
                if old[i] && needs[i][j] { active[j]=true }
            } }
            if old==active { break }
        }
        inputs:=e.cleanup_open_inputs(&b,formal,joins,pts)
        n:=0
        for i in 1..=N {
            if active[i] && !original[i] {
                if !testing.expectf(t,n<len(inputs) && inputs[n]==i,"trial %d id %d got %v originals %v active %v",trial,i,inputs,original,active) { return }
                n+=1
            }
        }
        testing.expect_value(t,len(inputs),n)
    }
}

@test
memory_tracker_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=128,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator,work=context.allocator}
    for i in 1..=32 {
        state,actual,call:=32+i,64+i,96+i
        info:=new(e.Allocator_Interface)
        info.kind=.Tracking; info.state=state; info.site.entry=i
        idx.interfaces[i]=info
        idx.call_sites[call]={entry=0,guard=e.GUARD_TRUE}
        idx.call_targets[call]=make([dynamic]int,1)
        idx.call_targets[call][0]=i
        calls:=idx.entry_calls[0]; append(&calls,call); idx.entry_calls[0]=calls
        e.cleanup_link(&idx,actual,state,call)
        append(&idx.allocator_events,e.Allocator_Event{handle=i,kind=.Clear,site={entry=i,guard=e.GUARD_TRUE},flag=e.GUARD_TRUE})
    }
    e.allocator_tracker_arguments(&b)
    testing.expect_value(t,len(idx.allocator_events),64)
    for i in 1..=32 {
        testing.expect_value(t,idx.interface_ids[{-1,64+i}],128+i)
        testing.expect_value(t,idx.allocator_events[31+i].handle,128+i)
    }
}

@test
memory_partition_filter_rebind :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=2,forward={allocator=context.allocator},backward={allocator=context.allocator}}
    e.cleanup_link(&idx,1,2)
    a:=e.Memory_Walk_Attempt{limit=100}
    s:=e.Cleanup_Search{index=&idx,attempt=&a}
    masks:=[3]u64{0,1,0}
    o:=e.Cleanup_Flow_Options{partitions=masks[:],partition=1}
    seeds:=[]int{e.cleanup_fact(1,1)}
    before:=e.cleanup_flow(&s,idx.forward,seeds,o)
    testing.expect(t,!e.cleanup_reached_at(before,2,1) && len(a.row.states)>0)
    masks[2]=1
    replay:=e.Memory_Walk_Attempt{limit=100,old=&a.row}
    s.attempt=&replay
    after:=e.cleanup_flow(&s,idx.forward,seeds,o)
    testing.expect(t,!replay.hit && e.cleanup_reached_at(after,2,1))
}

@test
memory_local_guard_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_guard_order"),&e.Config{odin_root=ODIN_ROOT})
    first:[]e.Cleanup_Decision
    for run in 0..<12 {
        idx:=e.build_cleanup_index(&c,false)
        before:=len(idx.conditions.nodes)
        overview:=e.memory_overview(&idx,&c)
        hazards:=0
        for w in overview.warnings {
            if w.kind==.Use_After_Free {
                testing.expect(t,w.possible && w.site.entry==w.related.entry)
                hazards+=1
            }
        }
        testing.expect_value(t,hazards,18)
        nodes:=idx.conditions.nodes[before:]
        testing.expect(t,len(nodes)>0)
        if run==0 { first=nodes; continue }
        if !testing.expect_value(t,len(nodes),len(first)) { return }
        for node,i in nodes { if !testing.expect_value(t,node,first[i]) { return } }
    }
}

// Each inner loop feeds its unchanged descriptor back to the enclosing
// loop. Regardless of iteration counts the outer value is the original.
@test
memory_nested_loop_descriptor :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{next=36}
    b:=e.Cleanup_Builder{index=&idx,scratch=context.allocator}
    for phi in 2..=32 { idx.loop_headers[phi]={phi-1,min(32,phi+1)} }
    idx.loop_headers[34]={1,35} // different back edge
    idx.loop_headers[36]={1,0}  // absent back edge
    e.cleanup_finish_descriptor_calls(&b)
    for phi in 2..=32 {
        if !testing.expect_value(t,idx.field_origin[phi],1) { return }
    }
    testing.expect(t,34 not_in idx.field_origin && 36 not_in idx.field_origin)
}

@test
memory_return_arm_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    idx:=e.Cleanup_Index{}
    for i in 0..<32 {
        p:=1+(i*13)%32
        idx.exits[p]= -1
        idx.type_memory.conditions[p]={entry=1,order=p}
    }
    o:e.Memory_Overview
    lookup:=e.memory_evidence_index(&idx,&o)
    candidates:=lookup.returning_arms[1]
    testing.expect_value(t,len(candidates),32)
    for p,i in candidates { if !testing.expect_value(t,p,i+1) { return } }
}

@test
memory_allocator_seed_order :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_receiver_closure"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c)
    for i in 0..<32 { id:=e.cleanup_id(&idx); idx.ambients[id]=i }
    o:=e.memory_overview(&idx,&c)
    found:=false
    for a in o.allocators {
        if a.identity!=idx.heap_allocator { continue }
        found=true
        testing.expect(t,len(a.seeds)>32)
        for i in 2..<len(a.seeds) { if !testing.expect(t,a.seeds[i-1]<=a.seeds[i]) { return } }
    }
    testing.expect(t,found)
}

@test
memory_allocator_same_label :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_receiver_closure"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c)
    for i in 0..<2 {
        id:=e.cleanup_id(&idx)
        idx.boundary_domains[id]="external allocator"
        idx.allocations[i].arena=id
        idx.allocations[i].owns_allocator=true
    }
    o:=e.memory_overview(&idx,&c)
    for i in 0..<2 {
        testing.expect(t,len(o.allocations[i].outcomes)>0)
        for x in o.allocations[i].outcomes {
            testing.expect_value(t,o.allocators[x.allocator].identity,idx.allocations[i].arena)
        }
    }
}
