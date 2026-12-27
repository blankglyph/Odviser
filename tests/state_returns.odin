package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_returns"

// Slots here and in the published evidence are one-based. Zero denotes
// a parameter that cannot reach a result via a modeled transfer.
check_return_inputs :: proc(t:^testing.T,c:^e.Catalog) {
    profile:e.State_Parameter_Profile
    idx:=e.build_state_index(c,{parameter_profile=&profile})
    // The shadowed procedure value has no resolved result type. Its field
    // gap must stay isolated from the resolved helpers.
    if !testing.expect(t,idx.ready && len(c.diagnostics)==0 && len(idx.gaps)==1) { return }
    testing.expect_value(t,idx.gaps[0].entry.name,"unresolved")
    testing.expect(t,profile.returns>0 && profile.projections>0 && profile.limits==1)
    Case :: struct {
        name:string, position:int, effect:e.State_Parameter_Effect,
        path:string, result:u16, reason:e.State_Parameter_Reason,
    }
    cases:=[]Case{
        {"observe",0,.Read_Only,"",0,.None},
        {"modify",0,.Direct,"value",0,.None},
        {"chain",0,.Direct,"value",0,.None},
        {"pass",0,.Indirect,"link.value",0,.None},
        {"separate",0,.Direct,"value",0,.None},
        {"separate",1,.Read_Only,"",0,.None},
        {"replace",0,.Read_Only,"",0,.None},
        {"replace",1,.Direct,"value",0,.None},
        {"forward",0,.Read_Only,"value",1,.None},
        {"via_address",0,.Direct,"value",0,.None},
        {"wrap",0,.Read_Only,"",1,.None},
        {"identity",0,.Read_Only,"",1,.None},
        {"next",0,.Read_Only,"link",1,.None},
        {"field",0,.Read_Only,"value",1,.None},
        {"set",0,.Direct,"^",0,.None},
        {"view",0,.Read_Only,"data[:]",1,.None},
        {"tail",0,.Read_Only,"[:]",1,.None},
        {"element",0,.Read_Only,"[]",1,.None},
        {"subslice",0,.Direct,"data[:][:][]",0,.None},
        {"element_write",0,.Direct,"data[:][]",0,.None},
        {"range_write",0,.Direct,"[:][]",0,.None},
        {"choose",0,.Read_Only,"",1,.None},
        {"choose",1,.Read_Only,"",1,.None},
        {"branch",0,.Direct,"value",0,.None},
        {"branch",1,.Direct,"value",0,.None},
        {"split",0,.Read_Only,"",1,.None},
        {"split",1,.Read_Only,"",2,.None},
        {"swap",0,.Read_Only,"",2,.None},
        {"swap",1,.Read_Only,"",1,.None},
        {"first",0,.Read_Only,"",0,.None},
        {"first",1,.Direct,"value",0,.None},
        {"second",0,.Read_Only,"",0,.None},
        {"second",1,.Direct,"value",0,.None},
        {"discard",0,.Read_Only,"",0,.None},
        {"child",0,.Read_Only,"child",1,.None},
        {"write_child",0,.Direct,"child.value",0,.None},
        {"copy_child",0,.Read_Only,"",0,.None},
        {"local",0,.Read_Only,"",0,.None},
        {"shared",0,.Direct,"link.value",0,.None},
        {"local_slice",0,.Read_Only,"",0,.None},
        {"shared_slice",0,.Direct,"data[:][]",0,.None},
        {"publish",0,.Unknown,"",0,.Store},
        {"store_second",0,.Read_Only,"",0,.None},
        {"store_second",1,.Unknown,"",0,.Store},
        {"opaque",0,.Unknown,"",0,.Call},
        {"unresolved",0,.Unknown,"",0,.Call},
        {"mixed",0,.Direct,"value",1,.None},
        {"mixed_call",0,.Indirect,"value",0,.None},
        {"escape",0,.Unknown,"",1,.Store},
        {"escape_call",0,.Direct,"value",0,.Store},
        {"recur",0,.Read_Only,"",1,.None},
        {"cycle",0,.Direct,"value",0,.None},
        {"descend",0,.Unknown,"",1,.Limit},
        {"deep",0,.Unknown,"",0,.Limit},
        {"named",0,.Unknown,"",0,.Return},
        {"named_call",0,.Unknown,"",0,.Return},
    }
    testing.expect_value(t,len(idx.parameters),len(cases))
    for x in cases {
        d:=state_fixture_entry(c,"state_returns",x.name)
        key:=e.State_Parameter_Key{d,x.position}
        p,status:=e.state_parameter_query(&idx,key)
        if !testing.expectf(t,status==.Ready && p!=nil,"Missing %s[%d]",x.name,x.position) { continue }
        testing.expectf(t,p.effect==x.effect,"%s[%d] got %v, expected %v",x.name,x.position,p.effect,x.effect)
        testing.expectf(t,p.returns_alias==(x.result!=0),"%s[%d] return flag",x.name,x.position)
        for &u in p.uses {
            if u.result!=0 {
                testing.expect_value(t,u.result,x.result)
                if x.effect==.Read_Only { testing.expect_value(t,parameter_path(u),x.path) }
            }
            if u.returned.argument==0 { continue }
            callee,source:=e.state_return_source(&idx,p,&u)
            testing.expect(t,callee.returns_alias && source.result!=0 && source.token!=nil)
            testing.expect(t,e.location(source.token).file==callee.binding.file)
        }
        gap:=e.state_parameter_explain(&idx,key,.Unknown)
        if x.reason==.None { testing.expectf(t,gap.status==.Invalid,"%s unexpected gap",x.name) }
        else if testing.expect(t,gap.status==.Ready && len(gap.hops)>0) {
            testing.expect_value(t,gap.hops[len(gap.hops)-1].use.reason,x.reason)
        }
        if x.effect!=.Direct && x.effect!=.Indirect { continue }
        trace:=e.state_parameter_explain(&idx,key,x.effect)
        if !testing.expect(t,trace.status==.Ready && len(trace.hops)>0) { continue }
        testing.expectf(t,parameter_path({path=trace.path[:]})==x.path,"%s got path %s",x.name,parameter_path({path=trace.path[:]}))
        u:=trace.hops[0].use
        if x.name!="set" && x.name!="mixed" && x.name!="mixed_call" {
            testing.expectf(t,u.via_alias && u.returned.argument!=0 && u.alias_offset!=0,"%s transfer",x.name)
        }
        if x.name=="branch" { testing.expect(t,u.deferred) }
        if x.name=="pass" {
            callee,source:=e.state_return_source(&idx,p,u)
            testing.expect(t,callee.key.entry.name=="field" && source.kind==.Address && len(trace.hops)==2)
        }
    }
}

@test
state_returns_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_returns")
    cache:=e.index_cache_path(test_root(t,"return-inputs"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_return_inputs(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_return_inputs(t,&cached)
    }
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c,{alias_limit=1,alias_depth=1})
    for name in ([]string{"branch","pass","subslice","deep"}) {
        d:=state_fixture_entry(&c,"state_returns",name)
        for i in 0..<(2 if name=="branch" else 1) {
            p,status:=e.state_parameter_query(&idx,{d,i})
            if !testing.expect(t,status==.Ready) { continue }
            testing.expectf(t,p.effect!=.Read_Only && p.proof[.Unknown].use!=0,"%s[%d] missing limit",name,i)
        }
    }
}

@test
state_return_runtime :: proc(t:^testing.T) {
    backing:=[3]int{1,2,3}
    a,b:fx.Node
    a.link=&b; a.data=backing[:]
    fx.identity(&a).value=4
    testing.expect_value(t,fx.observe(&a),4)
    fx.modify(&a); testing.expect_value(t,a.value,5)
    fx.pass(&a); testing.expect_value(t,b.value,11)
    fx.subslice(&a); fx.element_write(&a)
    testing.expect(t,backing==[3]int{1,12,4})
    fx.range_write(backing[:])
    testing.expect(t,backing==[3]int{1,13,5})
    fx.local(&a); fx.local_slice(&a)
    testing.expect(t,a.value==5 && a.fixed[1]==0)
    fx.shared(&a); fx.shared_slice(&a)
    testing.expect(t,b.value==17 && backing[1]==19)
    box:fx.Box
    fx.copy_child(&box); testing.expect_value(t,box.child.value,0)
    fx.write_child(&box); testing.expect_value(t,box.child.value,15)
    fx.first(&a,&b); testing.expect(t,a.value==5 && b.value==13)
    fx.second(&a,&b); testing.expect(t,a.value==5 && b.value==14)
    fx.branch(&a,&b,false); testing.expect_value(t,a.value,6)
    fx.branch(&a,&b,true); testing.expect_value(t,b.value,15)
    fx.cycle(&a); testing.expect_value(t,a.value,22)
    fx.named_call(&a); testing.expect_value(t,a.value,23)
}
