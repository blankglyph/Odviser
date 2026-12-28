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

check_when_scope :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    if !testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0) { return }
    Case :: struct { name:string, effect:e.State_Parameter_Effect }
    cases:=[]Case{
        {"local_setting",.Direct},
        {"conditional_value",.Direct},
        {"local_callback",.Indirect},
        {"argument",.Indirect},
        {"nested",.Indirect},
        {"target_setting",.Direct if c.build_target=="windows_amd64" else .Read_Only},
        {"uncertain",.Direct},
        {"read_only",.Read_Only},
    }
    testing.expect_value(t,len(idx.contracts),len(cases))
    for x in cases {
        key:=e.State_Parameter_Key{state_fixture_entry(c,"state_when_scope",x.name),0}
        p,status:=e.state_parameter_query(&idx,key)
        if !testing.expectf(t,status==.Ready && p!=nil,"Missing %s",x.name) { continue }
        testing.expectf(t,p.effect==x.effect,"%s got %v, want %v",x.name,p.effect,x.effect)
        contract,ready:=e.state_contract_query(&idx,key)
        expected:=e.State_Contract_Status.Verified if x.effect==.Read_Only else e.State_Contract_Status.Violated
        testing.expectf(t,ready==.Ready && contract!=nil && contract.status==expected,"%s should be %v",x.name,expected)
    }
}

@test
state_when_scope_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_when_scope")
    cache:=e.index_cache_path(test_root(t,"when-scope"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_when_scope(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        if !testing.expect(t,cached.syntax_pending && !syntax.stale) { continue }
        e.apply_catalog_syntax(&cached,&syntax)
        check_when_scope(t,&cached)
    }
}
