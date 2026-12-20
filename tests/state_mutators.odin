package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_mutators"

check_mutator_inputs :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0)
    Case :: struct {
        name:string, position:int, effect:e.State_Parameter_Effect, path,token:string,
    }
    cases:=[]Case{
        {"push",0,.Direct,"^","append"},
        {"wrapper",0,.Indirect,"data","append"},
        {"first",0,.Direct,"data","ordered_remove"},
        {"fast",0,.Direct,"data","unordered_remove"},
        {"drop",0,.Direct,"data","remove_range"},
        {"reset",0,.Direct,"data","clear"},
        {"named",0,.Direct,"data","ordered_remove"},
        {"alias",0,.Direct,"data","append"},
        {"copy_header",0,.Read_Only,"",""},
        {"copy_elements",0,.Direct,"data[]","ordered_remove"},
        {"copy_forward",0,.Indirect,"data[]","append"},
        {"copy_fixed",0,.Read_Only,"",""},
        {"inline_data",0,.Direct,"small","append"},
        {"rows",0,.Direct,"[].data","clear"},
        {"retain",0,.Direct,"^","append"},
        {"retain",1,.Unknown,"","b"},
        {"shadow",0,.Unknown,"","dst"},
        {"observe",0,.Read_Only,"",""},
        {"unsupported",0,.Unknown,"","dst"},
        {"pick",0,.Unknown,"","a"},
        {"pick",1,.Unknown,"","b"},
        {"sibling",0,.Direct,"data","append"},
        {"sibling",1,.Read_Only,"",""},
        {"index",0,.Direct,"^[].data","clear"},
        {"index_copy",0,.Indirect,"[].data","clear"},
    }
    testing.expect_value(t,len(idx.parameters),len(cases))
    for x in cases {
        d:=state_fixture_entry(c,"state_mutators",x.name)
        p,status:=e.state_parameter_query(&idx,{d,x.position})
        if !testing.expectf(t,status==.Ready,"%s[%d] unavailable",x.name,x.position) { continue }
        if !testing.expectf(t,p.effect==x.effect,"%s[%d] got %v, want %v",x.name,x.position,p.effect,x.effect) { continue }
        testing.expect_value(t,p.proof[.Unknown].use!=0,x.effect==.Unknown)
        if x.effect==.Read_Only { continue }
        trace:=e.state_parameter_explain(&idx,p.key,x.effect)
        if !testing.expect_value(t,len(trace.hops),1+int(x.effect==.Indirect)) { continue }
        last:=trace.hops[len(trace.hops)-1]
        testing.expectf(t,parameter_path({path=trace.path[:]})==x.path,"%s got %s",x.name,parameter_path({path=trace.path[:]}))
        testing.expect_value(t,e.source_slice(last.parameter.key.entry.file,last.use.token),x.token)
        if x.effect==.Unknown { testing.expect_value(t,last.use.reason,e.State_Parameter_Reason.Call) }
        else { testing.expect_value(t,last.use.kind,e.State_Access_Kind.Read_Write) }
        if x.name=="alias" { testing.expect(t,last.use.deferred && last.use.alias_offset>0) }
    }
    // A modeled builtin doesn't add a textual assignment to the field.
    owner:=state_fixture_entry(c,"state_mutators","Buffer")
    q:=e.state_query(&idx,e.State_Target{owner,"data"})
    testing.expect(t,q.status==.Ready && q.writers==0)
}

@test
state_mutator_inputs :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_mutators")
    cache:=e.index_cache_path(test_root(t,"mutator-inputs"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_mutator_inputs(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_mutator_inputs(t,&cached)
    }
}

@test
state_mutator_runtime :: proc(t:^testing.T) {
    b:=fx.Buffer{data=make([dynamic]int,0,8)}
    defer delete(b.data)
    fx.wrapper(&b); fx.alias(&b)
    testing.expect(t,len(b.data)==2 && b.data[0]==7 && b.data[1]==6)
    fx.copy_header(&b); fx.copy_fixed(&b)
    testing.expect(t,len(b.data)==2 && len(b.small)==0)
    fx.copy_elements(&b)
    testing.expect(t,len(b.data)==2 && b.data[0]==6)
    fx.inline_data(&b); testing.expect_value(t,b.small[0],1)
    fx.reset(&b); testing.expect_value(t,len(b.data),0)
    buffers:=[1]fx.Buffer{b}
    fx.wrapper(&buffers[0]); fx.index_copy(buffers[:])
    testing.expect_value(t,len(buffers[0].data),0)
}
