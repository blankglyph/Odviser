package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_witnesses"

check_field_examples :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    row:=state_fixture_entry(c,"state_witnesses","Row")
    target:=e.State_Target{row,"value"}
    direct:=e.state_query(&idx,target)
    testing.expect(t,direct.writers==2 && direct.readers==1 && len(direct.occurrences)==6)
    key:=e.State_Parameter_Key{state_fixture_entry(c,"state_witnesses","root"),0}
    headline:=e.state_parameter_explain(&idx,key,.Indirect)
    if !testing.expect(t,len(headline.hops)==2 && headline.hops[0].parameter.effect==.Direct &&
        parameter_path({path=headline.path[:]})=="flag") { return }

    // Source lines of every call and terminal store, including both routes
    // through the same leaf, same-line calls and two distinct assignments.
    Case :: struct { input,path:string, lines:[]int }
    want:=[]Case{
        {"select_slot","value",{17,15,14}},
        {"leaf","value",{21,11}}, {"leaf","value",{21,12}}, {"leaf","value",{22,15,14}},
        {"root","value",{27,21,11}}, {"root","value",{27,21,12}},
        {"root","value",{27,22,15,14}}, {"root","value",{28,17,15,14}},
        {"both","value",{30,11}}, {"both","value",{30,12}},
        {"both","next.value",{30,11}}, {"both","next.value",{30,12}},
        {"local","next.value",{31,30,11}}, {"local","next.value",{31,30,12}},
        {"promoted","row.value",{32,15,14}}, {"recursive","value",{35,36}},
    }
    found:=e.state_field_examples(&idx,target)
    if !testing.expect(t,found.status==.Ready && !found.limited && found.inputs==7 &&
        len(found.examples)==len(want)) { return }
    for example,i in found.examples {
        x:=want[i]
        trace:=e.state_field_explain(&idx,example)
        if !testing.expect(t,trace.status==.Ready && !trace.more && !trace.path_limited &&
            len(trace.hops)==len(x.lines) && len(trace.path)>0) { continue }
        testing.expect_value(t,trace.hops[0].parameter.key.entry.name,x.input)
        testing.expect_value(t,parameter_path({path=trace.path[:]}),x.path)
        testing.expect_value(t,trace.path[len(trace.path)-1].field,target)
        for h,j in trace.hops {
            if j+1==len(trace.hops) {
                testing.expect(t,h.call==nil && (h.use.kind==.Write || h.use.kind==.Read_Write))
                testing.expect_value(t,e.location(h.use.token).line,x.lines[j])
            } else {
                testing.expect_value(t,e.location(h.call).line,x.lines[j])
                testing.expect(t,&idx.parameters[idx.calls[h.use.call-1].callee]==trace.hops[j+1].parameter)
            }
        }
    }
    testing.expect(t,found.examples[7].hops[1].use.returned.argument!=0 && found.examples[7].hops[1].use.deferred)
    testing.expect(t,found.examples[4].hops[1].use.alias_offset!=0)
    testing.expect(t,e.location(found.examples[8].hops[0].call).column==24 && e.location(found.examples[10].hops[0].call).column==34)
    other:=e.state_field_examples(&idx,e.State_Target{state_fixture_entry(c,"state_witnesses","Other"),"value"})
    testing.expect(t,len(other.examples)==1 && other.examples[0].hops[0].parameter.key.entry.name=="other")
    testing.expect(t,len(e.state_field_examples(&idx,e.State_Target{row,"values"}).examples)==0)
    items:=e.state_field_examples(&idx,e.State_Target{state_fixture_entry(c,"state_witnesses","List"),"items"})
    testing.expect(t,len(items.examples)==1 && items.examples[0].hops[1].use.model==.Builtin)
    // Querying another field must leave the default proof and totals intact.
    testing.expect(t,e.state_parameter_explain(&idx,key,.Indirect).hops[0]==headline.hops[0])
    testing.expect_value(t,e.state_query(&idx,target).writers,direct.writers)
}

@test
state_field_examples_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_witnesses")
    cache:=e.index_cache_path(test_root(t,"field-examples"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_field_examples(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_field_examples(t,&cached)
    }
}

@test
state_field_examples_require_current_generation_and_complete_path :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_witnesses"),&e.Config{})
    target:=e.State_Target{state_fixture_entry(&c,"state_witnesses","Row"),"value"}
    idx:=e.build_state_index(&c,{alias_depth=1})
    result:=e.state_field_examples(&idx,target)
    if !testing.expect(t,result.limited && len(result.examples)>0) { return }
    for example in result.examples {
        trace:=e.state_field_explain(&idx,example)
        testing.expect(t,!trace.path_limited && len(trace.path)==1 && trace.path[0].field==target)
    }
    other:=e.build_state_index(&c)
    testing.expect(t,e.state_field_explain(&other,result.examples[0]).status==.Invalid)
    global:=state_fixture_entry(&c,"state_witnesses","global")
    testing.expect(t,e.state_field_examples(&idx,e.State_Target{global,""}).status==.Invalid)
    testing.expect(t,e.state_field_examples(&idx,e.State_Target{target.owner,"missing"}).status==.Invalid)
    c.syntax_pending=true
    testing.expect(t,e.state_field_examples(&idx,target).status==.Unavailable)
    c.syntax_pending=false; c.syntax_stale=true
    testing.expect(t,e.state_field_examples(&idx,target).status==.Stale)
    testing.expect(t,e.state_field_explain(&idx,result.examples[0]).status==.Stale)
    c.syntax_stale=false; idx.cancelled=true
    testing.expect(t,e.state_field_examples(&idx,target).status==.Cancelled)
}

@test
state_field_examples_runtime :: proc(t:^testing.T) {
    next:fx.Row
    p:=fx.Row{value=2,next=&next}
    fx.local(&p)
    testing.expect(t,p.value==2 && next.value==6)
    fx.root(&p)
    testing.expect(t,p.value==9 && p.flag==2)
    fx.recursive(&p,3)
    testing.expect_value(t,p.value,8)
}
