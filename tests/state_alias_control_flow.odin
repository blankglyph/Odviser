package acceptance

import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_alias_control_flow"

@test
state_alias_control_flow_runtime :: proc(t:^testing.T) {
    row:fx.Row
    fx.target_alias(&row)
    testing.expect(t,row.primary==42 || row.secondary==42)
    a,b:int
    fx.target_pair(&a,&b)
    testing.expect(t,a==1 && b==0 || b==1 && a==0)
    a,b=0,0
    fx.target_replaced(&a)
    fx.before_exit(&a)
    testing.expect_value(t,a,0)
    fx.deferred_assignment(&a)
    testing.expect_value(t,a,42)
    fx.deferred_order(&a,&b)
    testing.expect(t,a==3 && b==0)
    fx.deferred_tuple(&a)
    testing.expect_value(t,a,4)
    fx.deferred_break(&a,false)
    testing.expect_value(t,a,4)
    fx.deferred_break(&a,true)
    testing.expect_value(t,a,5)
    fx.deferred_continue(&a,false)
    testing.expect_value(t,a,5)
    fx.deferred_continue(&a,true)
    testing.expect_value(t,a,7)
    fx.deferred_return(&a,true)
    fx.deferred_return(&a,false)
    testing.expect_value(t,a,7)
    fx.deferred_nested(&a)
    testing.expect_value(t,a,6)
}

check_state_alias_control_flow :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    if !testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0) { return }
    Case :: struct { name:string, input:int, writes:[]string }
    cases:=[]Case{
        {"target_alias",0,{"primary","secondary"}},
        {"target_pair",0,{"^"}},
        {"target_pair",1,{"^"}},
        {"target_replaced",0,{}},
        {"deferred_assignment",0,{"^"}},
        {"before_exit",0,{}},
        {"deferred_order",0,{"^"}},
        {"deferred_order",1,{}},
        {"deferred_tuple",0,{"^"}},
        {"deferred_break",0,{"^"}},
        {"deferred_continue",0,{"^"}},
        {"deferred_return",0,{}},
        {"deferred_nested",0,{"^"}},
    }
    testing.expect_value(t,len(idx.parameters),len(cases))
    for x in cases {
        d:=state_fixture_entry(c,"state_alias_control_flow",x.name)
        p,status:=e.state_parameter_query(&idx,{d,x.input})
        if !testing.expectf(t,status==.Ready && p!=nil,"Missing %s[%d]",x.name,x.input) { continue }
        effect:=e.State_Parameter_Effect.Direct if len(x.writes)>0 else e.State_Parameter_Effect.Read_Only
        testing.expectf(t,p.effect==effect,"%s[%d] got %v, want %v",x.name,x.input,p.effect,effect)
        writes:[dynamic]string
        for u in p.uses {
            if u.kind!=.Write { continue }
            testing.expect(t,u.via_alias && u.alias_offset>0 && !u.deferred)
            append(&writes,parameter_path(u))
        }
        slice.sort(writes[:])
        testing.expectf(t,slice.equal(writes[:],x.writes),"%s[%d] got %v, want %v",x.name,x.input,writes[:],x.writes)
    }
    testing.expect_value(t,len(idx.contracts),3)
    testing.expect_value(t,idx.contract_counts[.Violated],2)
    testing.expect_value(t,idx.contract_counts[.Verified],1)
    _,ok:=e.state_contract_report(&idx)
    testing.expect(t,!ok)
}

@test
state_alias_control_flow_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_alias_control_flow")
    cache:=e.index_cache_path(test_root(t,"alias-control-flow"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_state_alias_control_flow(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        if !testing.expect(t,cached.syntax_pending && !syntax.stale) { continue }
        e.apply_catalog_syntax(&cached,&syntax)
        check_state_alias_control_flow(t,&cached)
    }
}
