package acceptance

import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_calls"

check_call_inputs :: proc(t:^testing.T,c:^e.Catalog,writes:bool) {
    profile:e.State_Parameter_Profile
    idx:=e.build_state_index(c,{parameter_profile=&profile})
    testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0)
    testing.expect(t,profile.resolved==len(idx.calls) && profile.unresolved==2)
    testing.expect(t,profile.facts>0 && profile.facts==profile.visits && profile.facts<=3*len(idx.parameters))
    Case :: struct {
        name:string, position:int, effect:e.State_Parameter_Effect,
        distance:int, first,terminal,path:string,
    }
    cases:=[]Case{
        {"set",0,.Direct,0,"","set","^"},
        {"write",0,.Direct,0,"","write","value"},
        {"read",0,.Read_Only,0,"","",""},
        {"selected",0,.Read_Only,0,"","",""},
        {"selected",2,.Direct,0,"","selected","value"},
        {"named",0,.Indirect,1,"selected(b=first, a=second)","selected","value"},
        {"named",1,.Read_Only,0,"","",""},
        {"defaulted",0,.Read_Only,0,"","",""},
        {"pick",0,.Indirect,1,"write(a if flag else b)","write","value"},
        {"pick",1,.Indirect,1,"write(a if flag else b)","write","value"},
        {"left",0,.Indirect,1,"write(q)","write","value"},
        {"right",0,.Indirect,1,"write(p)","write","value"},
        {"diamond",0,.Indirect,2,"right(p)","write","value"},
        {"shorter",0,.Indirect,1,"write(p)","write","value"},
        {"depth",0,.Indirect,2,"left(&p.inner)","write","inner.value"},
        {"address",0,.Indirect,1,"set(n)","set","value"},
        {"pass",0,.Indirect,1,"set(v)","set","^"},
        {"field",0,.Indirect,2,"pass(&p.value)","set","value"},
        {"element",0,.Direct,0,"","element","[]"},
        {"slice_call",0,.Indirect,1,"element(p.data[1:])","element","data[:][]"},
        {"array_call",0,.Indirect,1,"element(p.fixed[:])","element","fixed[:][]"},
        {"array_alias",0,.Direct,0,"","array_alias","fixed[:][]"},
        {"copy_array",0,.Read_Only,0,"","",""},
        {"copy_slice",0,.Indirect,2,"slice_call(&q)","element","data[:][]"},
        {"both",0,.Indirect,1,"write(p)","write","value"},
        {"copy_slot",0,.Read_Only,0,"","",""},
        {"copy_deep",0,.Indirect,2,"both(&q)","element","data[]"},
        {"copy_alias",0,.Indirect,2,"both(x)","element","data[]"},
        {"next",0,.Indirect,1,"write(p.next)","write","next.value"},
        {"nested",0,.Indirect,2,"next(p.next)","write","next.next.value"},
        {"pure_a",0,.Read_Only,0,"","",""},
        {"pure_b",0,.Read_Only,0,"","",""},
        {"cycle_a",0,.Indirect,2,"cycle_b(p,n-1)","write","value"},
        {"cycle_b",0,.Indirect,1,"write(p)","write","value"},
        {"self",0,.Read_Only,0,"","",""},
        {"opaque",0,.Unknown,0,"","opaque",""},
        {"unknown_a",0,.Unknown,2,"unknown_b(p,n-1)","opaque",""},
        {"unknown_b",0,.Unknown,1,"opaque(p,write)","opaque",""},
        {"mixed",0,.Direct,0,"","mixed","value"},
        {"read_void",0,.Read_Only,0,"","",""},
        {"shadow",0,.Unknown,0,"","shadow",""},
        {"inner_read",0,.Read_Only,0,"","",""},
        {"bound",0,.Indirect if writes else .Read_Only,1,"write(p)","write","value"},
    }
    testing.expect_value(t,len(idx.parameters),len(cases))
    for x in cases {
        d:=state_fixture_entry(c,"state_calls",x.name)
        p,status:=e.state_parameter_query(&idx,{d,x.position})
        if !testing.expectf(t,status==.Ready,"%s[%d] unavailable",x.name,x.position) { continue }
        testing.expectf(t,p.effect==x.effect,"%s[%d] got %v, want %v",x.name,x.position,p.effect,x.effect)
        trace:=e.state_parameter_explain(&idx,p.key,x.effect)
        testing.expect(t,trace.status==.Ready && !trace.more && !trace.path_limited)
        if x.effect==.Read_Only {
            testing.expect(t,len(trace.hops)==0 && p.proof[.Unknown].use==0 && p.indirect.use==0)
            continue
        }
        if !testing.expectf(t,len(trace.hops)==x.distance+1,"%s wrong trace length",x.name) { continue }
        first,last:=trace.hops[0],trace.hops[x.distance]
        if x.distance>0 {
            testing.expect_value(t,e.source_slice(d.file,first.call),x.first)
            testing.expect_value(t,first.use.deferred,x.name=="field")
        }
        testing.expect_value(t,last.parameter.key.entry.name,x.terminal)
        testing.expect_value(t,last.parameter.key.position,2 if x.terminal=="selected" else 0)
        testing.expect(t,last.call==nil)
        if x.effect==.Unknown {
            testing.expect_value(t,last.use.reason,e.State_Parameter_Reason.Call)
        } else {
            testing.expect(t,last.use.kind==.Write || last.use.kind==.Read_Write)
            testing.expect_value(t,parameter_path({path=trace.path[:]}),x.path)
        }
        if x.name=="mixed" {
            for effect in ([2]e.State_Parameter_Effect{.Indirect,.Unknown}) {
                other:=e.state_parameter_explain(&idx,p.key,effect)
                if testing.expect_value(t,len(other.hops),2) {
                    testing.expect_value(t,other.hops[1].parameter.key.entry.name,"write" if effect==.Indirect else "opaque")
                }
            }
        }
    }
}

@test
state_call_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_calls")
    cache:=e.index_cache_path(test_root(t,"call-inputs"))
    for writes in ([2]bool{false,true}) {
        cfg:=e.Config{target="windows_amd64" if writes else "linux_amd64"}
        if writes { append(&cfg.defines,"WRITES=true") }
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_call_inputs(t,&c,writes)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_call_inputs(t,&cached,writes)
    }
}

@test
state_call_path_limit_and_lifetime :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_calls")
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c,{alias_depth=1})
    key:=e.State_Parameter_Key{state_fixture_entry(&c,"state_calls","nested"),0}
    full:=e.state_parameter_explain(&idx,key,.Indirect)
    testing.expect(t,full.path_limited && len(full.path)==1 && len(full.hops)==3 && !full.more)
    page:=e.state_parameter_explain(&idx,key,.Indirect,1)
    testing.expect(t,page.more && len(page.hops)==1 && page.hops[0].call!=nil)
    other:=e.build_state_index(&c)
    testing.expect_value(t,e.state_parameter_more(&other,&page,1),e.State_Query_Status.Invalid)
    testing.expect_value(t,e.state_parameter_more(&idx,&page,1),e.State_Query_Status.Ready)
    testing.expect(t,page.more && page.path_limited && len(page.hops)==2)
    c.syntax_stale=true
    testing.expect_value(t,e.state_parameter_more(&idx,&page,1),e.State_Query_Status.Stale)
    c.syntax_stale=false
    testing.expect_value(t,e.state_parameter_more(&idx,&page,1),e.State_Query_Status.Ready)
    testing.expect(t,!page.more && len(page.hops)==3 && page.hops[2].use==full.hops[2].use)
    c.syntax_stale=true
    testing.expect_value(t,e.state_parameter_explain(&idx,key,.Indirect).status,e.State_Query_Status.Stale)
    c.syntax_stale=false
    idx.cancelled=true
    testing.expect_value(t,e.state_parameter_explain(&idx,key,.Indirect).status,e.State_Query_Status.Cancelled)
}

@test
state_call_runtime_controls :: proc(t:^testing.T) {
    data:=[2]int{1,2}
    a,b:=fx.Cell{value=8,data=data[:]},fx.Cell{value=1}
    fx.copy_slot(&a); fx.copy_deep(&a); fx.pure_a(&a,4)
    testing.expect(t,a.value==8 && data[0]==13)
    fx.copy_array(&a); fx.copy_slice(&a)
    testing.expect(t,a.fixed[0]==0 && data[1]==13)
    data[1]=2
    fx.named(&a,&b)
    testing.expect(t,a.value==2 && b.value==1)
    fx.cycle_a(&a,3)
    testing.expect_value(t,a.value,5)
    fx.field(&a); fx.slice_call(&a)
    testing.expect(t,a.value==11 && data[1]==13)
}
@test
state_call_scope_and_opaque_targets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"call-scope")
    library:=test_root(t,"call-library")
    model:=e.join_path(library,"model")
    testing.expect(t,os.make_directory(model)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(model,"store.odin"),`package model
write :: proc(p:^int) { p^ = 3 }
identity :: proc(p:^int) -> ^int { return p }
`)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"extra_test.odin"),`package probe
test_write :: proc(p:^int) { p^ = 2 }
test_id :: proc(p:^int) -> ^int { return p }
`)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),`package probe
import m "deps:model"
foreign import c "system:c"
foreign c { external :: proc(p:^int) --- }
dependency :: proc(p:^int) { m.write(p) }
imported_result :: proc(p:^int) { m.identity(p)^ = 3 }
test_result :: proc(p:^int) { test_id(p)^ = 3 }
extra :: proc(p:^int) { test_write(p) }
Row :: struct { value:int }
through_dependency :: proc(p:^Row) { m.write(&p.value) }
through_test :: proc(p:^Row) { test_write(&p.value) }
native :: proc(p:^int) { external(p) }
missing :: proc(p:^int) { unavailable(p) }
unmodeled :: proc(p:[]^int, q:[]^int) { copy(q,p) }
`)==nil)
    cfg:=e.Config{}
    append(&cfg.collections,e.Collection{name="deps",path=library})
    c:=e.build_catalog(root,&cfg)
    for deps in ([2]bool{false,true}) {
        for tests in ([2]bool{false,true}) {
            idx:=e.build_state_index(&c,{include_dependencies=deps,include_tests=tests})
            field:=e.State_Target{state_fixture_entry(&c,"probe","Row"),"value"}
            found:=e.state_field_examples(&idx,field)
            testing.expect(t,found.status==.Ready && len(found.examples)==int(deps)+int(tests))
            for example in found.examples {
                name:=example.hops[0].parameter.key.entry.name
                testing.expect(t,deps && name=="through_dependency" || tests && name=="through_test")
            }
            for name in ([]string{"dependency","extra","native","missing","unmodeled","imported_result","test_result"}) {
                d:=state_fixture_entry(&c,"probe",name)
                p,status:=e.state_parameter_query(&idx,{d,0})
                if !testing.expectf(t,status==.Ready,"%s missing",name) { continue }
                resolved:=name=="dependency" && deps || name=="extra" && tests
                returned:=name=="imported_result" && deps || name=="test_result" && tests
                want:=e.State_Parameter_Effect.Direct if returned else .Indirect if resolved else .Unknown
                testing.expectf(t,p.effect==want,"%s got %v, want %v",name,p.effect,want)
                if !resolved && !returned { testing.expect(t,len(p.uses)==1 && p.uses[0].reason==.Call) }
            }
        }
    }
}
