package acceptance

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_aliases"

check_alias_inputs :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0)
    Case :: struct {
        name:string,
        effects:[]e.State_Parameter_Effect,
        path,anchor:string,
        reason:e.State_Parameter_Reason,
    }
    cases:=[]Case{
        {"chain",{.Direct},"value","m^ +=",.None},
        {"swap",{.Read_Only,.Direct},"value","x.value =",.None},
        {"clear_local",{.Read_Only},"","",.None},
        {"choose",{.Direct,.Direct},"value","q.value =",.None},
        {"replace",{.Read_Only,.Direct,.Direct},"value","q.value =",.None},
        {"ternary",{.Direct,.Direct},"value","q.value +=",.None},
        {"cases",{.Read_Only,.Direct,.Direct},"value","q.value =",.None},
        {"loop",{.Direct,.Direct,.Direct},"value","x.value +=",.None},
        {"short_break",{.Direct},"value","q.value +=",.None},
        {"short_continue",{.Direct},"value","q.value +=",.None},
        {"short_fallthrough",{.Direct},"value","q.value +=",.None},
        {"short_replaced",{.Read_Only},"","",.None},
        {"back",{.Direct,.Direct},"value","q.value =",.None},
        {"late",{.Direct},"value","q.value +=",.None},
        {"nested",{.Read_Only},"","",.None},
        {"copy_inline",{.Read_Only},"","",.None},
        {"copy_ptr",{.Direct},"next.value","r.value =",.None},
        {"copy_slice",{.Direct},"data[:][]","s[0] +=",.None},
        {"slice_alias",{.Direct},"[:][]","n^ =",.None},
        {"store_ptr",{.Unknown},"","",.Store},
        {"return_ptr",{.Read_Only},"","",.None},
        {"container",{.Unknown},"","",.Store},
        {"invoke",{.Unknown},"","",.Call},
        {"mixed",{.Direct,.Unknown},"value","a.value =",.Store},
        {"depth",{.Direct},"next.next.value","y.value =",.None},
        {"cycle",{.Unknown},"","",.Limit},
        {"early",{.Direct,.Read_Only},"value","q.value =",.None},
        {"post",{.Direct,.Direct},"value","q.value +=",.None},
        {"address_join",{.Direct,.Direct},"^.value","h^^.value =",.None},
        {"pin",{.Direct,.Read_Only},"value","n^ =",.None},
        {"field_slot",{.Direct},"next^.value","slot^^.value =",.None},
    }
    count:=0
    for x in cases {
        d:=state_fixture_entry(c,"state_aliases",x.name)
        if !testing.expectf(t,d!=nil,"Missing %s",x.name) { continue }
        for want,i in x.effects {
            count+=1
            p,status:=e.state_parameter_query(&idx,{d,i})
            if !testing.expectf(t,status==.Ready && p!=nil,"%s[%d] missing",x.name,i) { continue }
            testing.expectf(t,p.effect==want,"%s[%d] got %v, want %v",x.name,i,p.effect,want)
            testing.expect_value(t,p.returns_alias,x.name=="return_ptr")
            stores,gaps,addresses:=0,0,0
            for u in p.uses {
                if u.kind==.Address { addresses+=1 }
                if u.reason!=.None {
                    testing.expectf(t,u.reason==x.reason && u.via_alias,"%s[%d] gap %v",x.name,i,u.reason)
                    gaps+=1
                } else if u.kind==.Write || u.kind==.Read_Write {
                    stores+=1
                    testing.expect_value(t,parameter_path(u),x.path)
                    span:=d.file.src[d.source.offset:d.source.end_offset]
                    start:=strings.index(span,x.anchor)
                    at:=e.location(u.token).offset-d.source.offset
                    testing.expectf(t,start>=0 && at>=start && at<start+len(x.anchor),"%s[%d] store offset %d",x.name,i,at)
                    testing.expect_value(t,u.via_alias,x.name!="mixed")
                    testing.expect_value(t,u.deferred,x.name=="late")
                    testing.expect_value(t,u.conditional,x.name=="loop" || x.name=="post" || x.name=="early" || x.name=="short_fallthrough")
                }
            }
            if x.name=="chain" || x.name=="slice_alias" { testing.expect_value(t,addresses,1) }
            testing.expect_value(t,stores,int(want==.Direct))
            testing.expect_value(t,gaps,int(x.reason!=.None))
        }
    }
    count+=check_deferred_aliases(t,c,&idx)
    testing.expect_value(t,len(idx.parameters),count)
}

check_deferred_aliases :: proc(t:^testing.T,c:^e.Catalog,idx:^e.State_Index) -> int {
    Case :: struct {
        name:string,
        effect:e.State_Parameter_Effect,
        paths:[]string,
    }
    cases:=[]Case{
        {"late_using",.Direct,{"value"}},
        {"late_caller",.Indirect,{"value"}},
        {"late_choice",.Direct,{"value"}},
        {"late_copy",.Direct,{"data[]","next.value"}},
        {"late_inline",.Read_Only,{}},
        {"late_promoted",.Direct,{"node.value"}},
        {"late_call",.Indirect,{"next.value"}},
        {"late_restore",.Direct,{"value","value"}},
        {"late_scoped",.Read_Only,{}},
        {"late_outer",.Direct,{"value"}},
        {"late_separate",.Read_Only,{}},
        {"using_pin",.Read_Only,{}},
        {"using_slot",.Direct,{"next^.value"}},
    }
    for x in cases {
        d:=state_fixture_entry(c,"state_aliases",x.name)
        p,status:=e.state_parameter_query(idx,{d,0})
        if !testing.expectf(t,status==.Ready && p!=nil,"%s missing",x.name) { continue }
        if !testing.expectf(t,p.effect==x.effect,"%s got %v, want %v",x.name,p.effect,x.effect) { continue }
        if x.effect==.Indirect {
            trace:=e.state_parameter_explain(idx,p.key,.Indirect)
            if !testing.expect_value(t,len(trace.hops),2) { continue }
            testing.expect_value(t,parameter_path({path=trace.path[:]}),x.paths[0])
            testing.expect_value(t,trace.hops[0].use.deferred,x.name=="late_call")
            testing.expect_value(t,trace.hops[1].use.deferred,x.name=="late_caller")
            continue
        }
        writes:[dynamic]string
        for u in p.uses {
            if u.kind!=.Write && u.kind!=.Read_Write { continue }
            testing.expect(t,u.via_alias && u.alias_offset>0)
            testing.expect_value(t,u.deferred,x.name!="using_slot")
            testing.expect_value(t,u.conditional,x.name=="late_promoted")
            append(&writes,parameter_path(u))
        }
        slice.sort(writes[:])
        testing.expectf(t,slice.equal(writes[:],x.paths),"%s got writes %v, want %v",x.name,writes[:],x.paths)
    }
    return len(cases)
}

@test
state_alias_inputs_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_aliases")
    cache:=e.index_cache_path(test_root(t,"alias-inputs"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_alias_inputs(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_alias_inputs(t,&cached)
    }
}

@test
state_alias_limits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_aliases"),&e.Config{})
    profile:e.State_Parameter_Profile
    idx:=e.build_state_index(&c,{alias_limit=1,alias_depth=1,parameter_profile=&profile})
    testing.expect(t,idx.ready && profile.largest==1 && profile.limits>0 && profile.edges>0 && profile.merges>0)
    for name in ([]string{"mixed","depth","loop"}) {
        d:=state_fixture_entry(&c,"state_aliases",name)
        count:=3 if name=="loop" else 2 if name=="mixed" else 1
        for i in 0..<count {
            p,status:=e.state_parameter_query(&idx,{d,i})
            if !testing.expect(t,status==.Ready) { continue }
            testing.expect(t,p.effect!=.Read_Only)
            if name=="mixed" && i==0 { testing.expect_value(t,p.effect,e.State_Parameter_Effect.Direct) }
            found:=false
            for u in p.uses { if u.reason==.Limit { found=true } }
            testing.expectf(t,found,"Missing limit on %s[%d]",name,i)
        }
    }
    p,_:=e.state_parameter_query(&idx,{state_fixture_entry(&c,"state_aliases","nested"),0})
    testing.expect_value(t,p.effect,e.State_Parameter_Effect.Read_Only)
}

@test
state_alias_runtime_controls :: proc(t:^testing.T) {
    data:=[2]int{10,11}
    a,b,c:fx.Node
    a.next=&c; a.data=data[:]
    fx.chain(&a); fx.swap(&a,&b)
    testing.expect(t,a.value==1 && b.value==3)
    fx.clear_local(&a); fx.copy_inline(&a)
    testing.expect(t,a.value==1 && a.fixed[0]==0)
    fx.loop(&a,&b,&c,3)
    testing.expect(t,a.value==2 && b.value==4 && c.value==1)
    fx.copy_ptr(&a); fx.copy_slice(&a)
    testing.expect(t,c.value==8 && data[1]==12)
    fx.slice_alias(a.data)
    testing.expect(t,data[1]==9)
    fx.replace(&a,&b,&c,false)
    testing.expect(t,a.value==2 && b.value==4 && c.value==5)
    fx.back(&a,&b,2)
    testing.expect(t,a.value==2 && b.value==7)
    fx.post(&a,&b,2)
    testing.expect(t,a.value==3 && b.value==8)
    fx.late(&a)
    testing.expect_value(t,a.value,4)
    fx.address_join(&a,&b,true)
    fx.pin(&a,&b)
    fx.field_slot(&a)
    testing.expect(t,a.value==13 && b.value==12 && c.value==14)
}

@test
state_deferred_alias_runtime :: proc(t:^testing.T) {
    data:=[1]int{0}
    b:fx.Node
    a:=fx.Node{next=&b,data=data[:]}
    fx.late_caller(&a)
    testing.expect_value(t,a.value,52)
    fx.late_choice(&a,false)
    testing.expect_value(t,a.value,52)
    fx.late_choice(&a,true)
    testing.expect_value(t,a.value,53)
    fx.late_copy(&a)
    testing.expect(t,a.value==53 && b.value==2 && data[0]==3)
    fx.late_call(&a)
    testing.expect_value(t,b.value,3)
    fx.late_restore(&a)
    fx.late_inline(&a)
    fx.late_scoped(&a)
    fx.late_separate(&a)
    fx.using_pin(&a)
    testing.expect_value(t,a.value,53)
    fx.late_outer(&a)
    testing.expect(t,a.value==8 && a.fixed[0]==0)
    fx.using_slot(&a)
    testing.expect_value(t,b.value,11)
    wrapper:fx.Wrapper
    fx.late_promoted(&wrapper)
    testing.expect_value(t,wrapper.value,5)
}

@test
state_short_circuit_runtime :: proc(t:^testing.T) {
    a:fx.Node
    fx.short_break(&a,false)
    testing.expect_value(t,a.value,1)
    fx.short_continue(&a,false)
    testing.expect_value(t,a.value,2)
    fx.short_fallthrough(&a,true)
    testing.expect_value(t,a.value,3)
    fx.short_break(&a,true)
    fx.short_continue(&a,true)
    fx.short_fallthrough(&a,false)
    fx.short_replaced(&a,false)
    testing.expect_value(t,a.value,3)
}
