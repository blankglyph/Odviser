package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_ranges"

check_range_inputs :: proc(t:^testing.T,c:^e.Catalog) {
    idx:=e.build_state_index(c)
    testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0)
    Case :: struct {
        name:string, position:int, effect:e.State_Parameter_Effect,
        path,token:string, gap:e.State_Parameter_Reason,
    }
    cases:=[]Case{
        {"sum",0,.Read_Only,"","",.None},
        {"increment",0,.Direct,"[].value","value",.None},
        {"replace",0,.Direct,"[]","x",.None},
        {"restore",0,.Direct,"[]","x",.None},
        {"change",0,.Direct,"value","value",.None},
        {"forward",0,.Indirect,"[].value","value",.None},
        {"local",0,.Read_Only,"","",.None},
        {"pointer",0,.Indirect,"[].value","value",.None},
        {"shared",0,.Direct,"[].data[]","row.data[0]",.None},
        {"inside",0,.Direct,"[].ptr^","p^",.None},
        {"tail",0,.Direct,"[:][].value","n^",.None},
        {"nested",0,.Direct,"[][].value","value",.None},
        {"fixed",0,.Direct,"rows[].value","value",.None},
        {"copied",0,.Read_Only,"","",.None},
        {"copied_ref",0,.Direct,"rows[].ptr^","row.ptr^",.None},
        {"growing",0,.Direct,"live[].value","value",.None},
        {"selected",0,.Direct,"[].value","value",.None},
        {"selected",1,.Direct,"[].value","value",.None},
        {"rebound",0,.Direct,"[].value","value",.None},
        {"rebound",1,.Read_Only,"","",.None},
        {"save",0,.Unknown,"[]","row",.Store},
        {"opaque",0,.Unknown,"[]","row",.Call},
        {"unmodeled",0,.Unknown,"lookup","lookup",.Range},
        {"mixed",0,.Direct,"[].value","value",.Call},
        {"later",0,.Direct,"[].value","value",.None},
        {"sibling",0,.Direct,"[].value","value",.None},
        {"sibling",1,.Read_Only,"","",.None},
        {"indirect_slice",0,.Direct,"^[]","x",.None},
        {"through_local",0,.Indirect,"[]","x",.None},
        {"via_copy",0,.Read_Only,"","",.None},
        {"choose",0,.Unknown,"","a",.Range},
        {"choose",1,.Unknown,"","b",.Range},
        {"late_view",0,.Direct,"rows[:][].ptr^","row.ptr^",.None},
        {"late_fixed",0,.Direct,"rows[].ptr^","row.ptr^",.None},
        {"replace_ptr",0,.Direct,"[]","row",.None},
        {"replace_ptr",1,.Unknown,"","other",.Store},
        {"publish",0,.Unknown,"","p",.Store},
    }
    testing.expect_value(t,len(idx.parameters),len(cases))
    for x in cases {
        d:=state_fixture_entry(c,"state_ranges",x.name)
        p,status:=e.state_parameter_query(&idx,{d,x.position})
        if !testing.expectf(t,status==.Ready,"%s[%d] unavailable",x.name,x.position) { continue }
        if !testing.expectf(t,p.effect==x.effect,"%s[%d] got %v, want %v",x.name,x.position,p.effect,x.effect) { continue }
        gap:=e.state_parameter_explain(&idx,p.key,.Unknown)
        if x.gap==.None { testing.expect_value(t,gap.status,e.State_Query_Status.Invalid) }
        else if testing.expect_value(t,len(gap.hops),1) { testing.expect_value(t,gap.hops[0].use.reason,x.gap) }
        trace:=e.state_parameter_explain(&idx,p.key,x.effect)
        testing.expect(t,trace.status==.Ready && !trace.more && !trace.path_limited)
        if x.effect==.Read_Only { continue }
        if !testing.expect_value(t,len(trace.hops),1+int(x.effect==.Indirect)) { continue }
        last:=trace.hops[len(trace.hops)-1]
        testing.expect_value(t,parameter_path({path=trace.path[:]}),x.path)
        testing.expect_value(t,e.source_slice(last.parameter.key.entry.file,last.use.token),x.token)
        first:=trace.hops[0].use
        if x.name=="forward" || x.name=="increment" {
            testing.expect(t,first.via_alias && first.conditional && first.alias_offset>0)
            at:=int(first.alias_offset)-1
            if at>=0 { testing.expect_value(t,d.file.src[at:at+3],"row") }
        }
        if x.name=="later" { testing.expect(t,first.deferred) }
    }
}

@test
state_range_inputs :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_ranges")
    cache:=e.index_cache_path(test_root(t,"range-inputs"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_range_inputs(t,&c)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_range_inputs(t,&cached)
        idx:=e.build_state_index(&c,{alias_depth=1,alias_limit=1})
        for name in ([]string{"nested","selected"}) {
            for i in 0..<1+int(name=="selected") {
                p,_:=e.state_parameter_query(&idx,{state_fixture_entry(&c,"state_ranges",name),i})
                gap:=e.state_parameter_explain(&idx,p.key,.Unknown)
                if testing.expect_value(t,len(gap.hops),1) { testing.expect_value(t,gap.hops[0].use.reason,e.State_Parameter_Reason.Limit) }
            }
        }
    }
}

@test
state_range_runtime :: proc(t:^testing.T) {
    data:=[1]int{4}
    rows:=[2]fx.Row{{value=2,data=data[:],ptr=&data[0]}, {value=1}}
    fx.local(rows[:])
    testing.expect_value(t,fx.sum(rows[:]),4)
    fx.increment(rows[:]); fx.tail(rows[:])
    testing.expect(t,rows[0].value==3 && rows[1].value==3)
    fx.shared(rows[:1]); testing.expect_value(t,data[0],5)
    fx.inside(rows[:1]); testing.expect_value(t,data[0],11)
    fx.restore(data[:]); testing.expect_value(t,data[0],11)
    fx.through_local(data[:]); testing.expect_value(t,data[0],6)
    table:=fx.Table{rows=rows}
    fx.copied(&table); fx.via_copy(&table)
    testing.expect_value(t,table.rows[0].value,3)
    table.rows[1].ptr=&data[0]
    fx.copied_ref(&table); testing.expect_value(t,data[0],2)
    fx.late_view(&table); testing.expect_value(t,data[0],15)
    fx.late_fixed(&table); testing.expect_value(t,data[0],16)
    fx.publish(&rows[0]); defer fx.targets[0]=nil
    testing.expect(t,fx.targets[0]==&rows[0])
    fx.forward(rows[:])
    testing.expect_value(t,rows[1].value,9)
}
