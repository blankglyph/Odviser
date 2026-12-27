package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_implicit_calls"

@test
state_implicit_calls_runtime :: proc(t:^testing.T) {
    p,q:int
    fx.implicit_cleanup(&p)
    testing.expect_value(t,p,42)
    p=0
    fx.snapshot(&p,&q)
    testing.expect(t,p==42 && q==0)
    p=0
    fx.rebound(&p,&q)
    testing.expect(t,p==42 && q==0)
    p=0
    fx.pure_cleanup(&p)
    testing.expect_value(t,p,0)
    fx.discard_result(&p)
    testing.expect_value(t,p,42)
    fx.named(&p,&q)
    testing.expect(t,p==43 && q==1)
    p=0
    for call in ([]proc(p:^int){fx.local_shadow,fx.sibling_call,fx.local_cleanup,fx.alias_shadow,fx.builtin_shadow}) {
        p=0
        call(&p)
        testing.expect_value(t,p,42)
    }
    p=0
    fx.local_read(&p)
    testing.expect_value(t,p,0)
    fx.scoped(&p)
    testing.expect_value(t,p,42)
    p=0
    fx.conditional_local(&p)
    testing.expect_value(t,p,42 if size_of(int)==8 else 0)
}

check_implicit_calls :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    if !testing.expect(t,idx.ready && len(c.diagnostics)==0) { return }
    Case :: struct {
        name:string, position:int, status:e.State_Contract_Status,
        target:string, slot:int, deferred:bool,
    }
    cases:=[]Case{
        {"begin",0,.Verified,"",0,false},
        {"implicit_cleanup",0,.Violated,"finish",0,true},
        {"snapshot",0,.Violated,"finish",0,true},
        {"snapshot",1,.Verified,"",0,false},
        {"rebound",0,.Unverified,"",0,true},
        {"rebound",1,.Unverified,"",0,true},
        {"pure_cleanup",0,.Verified,"",0,false},
        {"discard_result",0,.Violated,"finish",0,true},
        {"named",0,.Violated,"finish_both",0,true},
        {"named",1,.Violated,"finish_both",2,true},
        {"local_shadow",0,.Violated,"local_shadow.touch",0,false},
        {"sibling_call",0,.Violated,"sibling_call.touch",0,false},
        {"local_cleanup",0,.Violated,"local_cleanup.touch",0,true},
        {"alias_shadow",0,.Unverified,"",0,false},
        {"builtin_shadow",0,.Violated,"builtin_shadow.len",0,false},
        {"local_read",0,.Verified,"",0,false},
        {"scoped",0,.Violated,"finish",0,false},
        {"conditional_local",0,.Unverified,"",0,false},
    }
    testing.expect_value(t,len(idx.contracts),len(cases))
    for x in cases {
        key:=e.State_Parameter_Key{state_fixture_entry(c,"state_implicit_calls",x.name),x.position}
        contract,status:=e.state_contract_query(&idx,key)
        if !testing.expectf(t,status==.Ready && contract!=nil,"Missing %s[%d]",x.name,x.position) { continue }
        testing.expectf(t,contract.status==x.status,"%s[%d] got %v, expected %v",x.name,x.position,contract.status,x.status)
        if x.status==.Unverified {
            gap:=e.state_parameter_explain(&idx,key,.Unknown)
            testing.expectf(t,len(gap.hops)==1 && gap.hops[0].use.reason==.Call && gap.hops[0].use.deferred==x.deferred,
                "Expected an unresolved call for %s[%d]",x.name,x.position)
        }
        if x.status!=.Violated { continue }
        trace:=e.state_parameter_explain(&idx,key,.Indirect)
        hops:=3 if x.name=="sibling_call" else 2
        if !testing.expectf(t,len(trace.hops)==hops,"Expected %d hops for %s[%d]",hops,x.name,x.position) { continue }
        first,last:=trace.hops[0],trace.hops[hops-1]
        testing.expect(t,first.call!=nil && first.use.deferred==x.deferred)
        testing.expect_value(t,last.parameter.key.entry.name,x.target)
        testing.expect_value(t,last.parameter.key.position,x.slot)
        if x.name=="discard_result" || x.name=="named" && x.position==1 {
            helper,source:=e.state_return_source(&idx,first.parameter,first.use)
            testing.expect(t,helper!=nil && source!=nil && source.result==1)
        }
    }
    report,ok:=e.state_contract_report(&idx)
    testing.expect(t,!ok && strings.contains(report,"Violated state_implicit_calls.implicit_cleanup(p)") &&
        strings.contains(report,"Violated state_implicit_calls.local_shadow(p)"))
}

@test
state_implicit_calls_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_implicit_calls")
    cache:=e.index_cache_path(test_root(t,"implicit-calls"))
    for target in ([2]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_implicit_calls(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_implicit_calls(t,&cached)
    }
}
