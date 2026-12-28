package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_when_scope"

@test
state_when_scope_runtime :: proc(t:^testing.T) {
    row:fx.Row
    fx.local_setting(&row)
    testing.expect_value(t,row.value,1)
    p:int
    fx.conditional_value(&p)
    testing.expect_value(t,p,2)
    fx.local_callback(&p)
    testing.expect_value(t,p,3)
    fx.argument(&p)
    testing.expect_value(t,p,4)
    fx.nested(&p)
    testing.expect_value(t,p,5)
    p=0
    fx.target_setting(&p)
    testing.expect_value(t,p,6 if ODIN_OS==.Windows else 0)
    p=0
    fx.uncertain(&p)
    testing.expect_value(t,p,7 if size_of(int)==8 else 0)
    p=0
    fx.read_only(&p)
    testing.expect_value(t,p,0)
}

When_Scope_Case :: struct { name:string, effect:e.State_Parameter_Effect }

check_when_scope :: proc(t:^testing.T,c:^e.Catalog,fixture:string,cases:[]When_Scope_Case) {
    idx:=e.build_state_index(c)
    if !testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0) { return }
    testing.expect_value(t,len(idx.contracts),len(cases))
    for x in cases {
        key:=e.State_Parameter_Key{state_fixture_entry(c,fixture,x.name),0}
        p,status:=e.state_parameter_query(&idx,key)
        if !testing.expectf(t,status==.Ready && p!=nil,"Missing %s.%s",fixture,x.name) { continue }
        testing.expectf(t,p.effect==x.effect,"%s.%s got %v, want %v",fixture,x.name,p.effect,x.effect)
        contract,ready:=e.state_contract_query(&idx,key)
        expected:=e.State_Contract_Status.Verified if x.effect==.Read_Only else e.State_Contract_Status.Violated
        testing.expectf(t,ready==.Ready && contract!=nil && contract.status==expected,"%s.%s should be %v",fixture,x.name,expected)
    }
}

check_when_scope_cache :: proc(t:^testing.T,fixture,target:string,cases:[]When_Scope_Case) {
    root:=e.absolute_path(e.join_path("tests/fixtures",fixture))
    cache:=e.index_cache_path(test_root(t,fixture))
    cfg:=e.Config{target=target}
    c:=e.build_catalog(root,&cfg,cache_path=cache)
    check_when_scope(t,&c,fixture,cases)
    cached:e.Catalog
    syntax:e.Catalog_Syntax
    e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
    if !testing.expect(t,cached.syntax_pending && !syntax.stale) { return }
    e.apply_catalog_syntax(&cached,&syntax)
    check_when_scope(t,&cached,fixture,cases)
}

@test
state_when_scope_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        check_when_scope_cache(t,"state_when_scope",target,{
            {"local_setting",.Direct},
            {"conditional_value",.Direct},
            {"local_callback",.Indirect},
            {"argument",.Indirect},
            {"nested",.Indirect},
            {"target_setting",.Direct if target=="windows_amd64" else .Read_Only},
            {"uncertain",.Direct},
            {"read_only",.Read_Only},
        })
    }
}
