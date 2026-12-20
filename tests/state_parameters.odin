package acceptance

import "core:mem"
import "core:os"
import e "../src/engine"
import "core:testing"

parameter_path :: proc(use:e.State_Parameter_Use) -> string {
    text:=""
    for step in use.path {
        switch step.kind {
        case .Field: text=e.cat(text,"." if text!="" else "",step.field.field)
        case .Dereference: text=e.cat(text,"^")
        case .Element: text=e.cat(text,"[]")
        case .Slice: text=e.cat(text,"[:]")
        }
    }
    return text
}

@test
state_parameter_phase_three_oracle :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_effects"),&e.Config{})
    idx:=e.build_state_index(&c)
    testing.expect_value(t,len(idx.parameters),len(effect_cases))
    effects:=[Effect_Label]e.State_Parameter_Effect{
        .Direct=.Direct, .Indirect=.Indirect, .Unknown=.Unknown, .Read_Only=.Read_Only,
    }
    for x in effect_cases {
        d:=state_fixture_entry(&c,"state_effects",x.procedure)
        p,status:=e.state_parameter_query(&idx,{d,x.position})
        if !testing.expectf(t,status==.Ready && p!=nil,"Missing %s.%s",x.procedure,x.formal) { continue }
        testing.expect_value(t,d.file.src[p.binding.offset:p.binding.end_offset],x.formal)
        want:=effects[x.label]
        why:=e.State_Parameter_Reason.Store if x.procedure=="publish" else e.State_Parameter_Reason.Call
        if want==.Indirect {
            trace:=e.state_parameter_explain(&idx,p.key,want)
            if testing.expect_value(t,len(trace.hops),2) {
                testing.expect_value(t,parameter_path({path=trace.path[:]}),x.path)
                testing.expect_value(t,trace.hops[0].use.via_alias,x.procedure=="relay")
                testing.expect_value(t,e.source_slice(d.file,trace.hops[0].call),x.anchor)
                testing.expect_value(t,trace.hops[1].parameter.key.position,0)
            }
        }
        testing.expectf(t,p.effect==want,"%s.%s got %v, want %v",x.procedure,x.formal,p.effect,want)
        writes,unknowns:=0,0
        for u in p.uses {
            if u.reason!=.None {
                testing.expectf(t,u.reason==why,"%s unexpected %v",x.procedure,u.reason)
                unknowns+=1
            } else if u.kind==.Write || u.kind==.Read_Write {
                testing.expect_value(t,parameter_path(u),x.path)
                writes+=1
            }
        }
        testing.expect_value(t,unknowns,int(want==.Unknown))
        testing.expect_value(t,writes,2 if x.procedure=="restore" else int(want==.Direct))
    }
}

check_parameter_inputs :: proc(t:^testing.T,c:^e.Catalog,left:bool) {
    idx:=e.build_state_index(c)
    testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0)
    Case :: struct {
        name:string, position:int, effect:e.State_Parameter_Effect,
        kind:e.State_Access_Kind, path:string, reason:e.State_Parameter_Reason,
    }
    cases:=[]Case{
        {"compare",0,.Read_Only,.Read,"",.None},
        {"compare",1,.Read_Only,.Read,"",.None},
        {"bare",0,.Read_Only,.Read,"",.None},
        {"address",0,.Read_Only,.Address,"value",.None},
        {"read",0,.Read_Only,.Read,"^",.None},
        {"read",1,.Read_Only,.Read,"[]",.None},
        {"scalar",1,.Read_Only,.Read,"value",.None},
        {"tuple",1,.Direct,.Write,"value",.None},
        {"tuple",2,.Direct,.Write,"value",.None},
        {"tuple",3,.Read_Only,.Read,"value",.None},
        {"store",0,.Direct,.Write,"^",.None},
        {"store",1,.Read_Only,.Read,"^",.None},
        {"replace",0,.Direct,.Write,"^",.None},
        {"inc",0,.Direct,.Read_Write,"link^.value",.None},
        {"promoted",0,.Direct,.Write,"cell.value",.None},
        {"implicit",0,.Direct,.Write,"cell.value",.None},
        {"later",0,.Direct,.Write,"items[].value",.None},
        {"slice_store",0,.Direct,.Write,"[:][]",.None},
        {"alias_type",0,.Direct,.Write,"value",.None},
        {"shadow",0,.Read_Only,.Read,"value",.None},
        {"select_target",int(!left),.Direct,.Write,"value",.None},
        {"keep",0,.Unknown,.Read,"",.Return},
        {"forward",0,.Unknown,.Read,"",.None},
        {"forward",1,.Read_Only,.Read,"value",.None},
        {"take",0,.Unknown,.Read,"",.Store},
        {"take",1,.Direct,.Write,"link",.None},
        {"through_address",0,.Indirect,.Address,"value",.None},
        {"mixed",0,.Direct,.Write,"value",.None},
    }
    testing.expect_value(t,len(idx.parameters),len(cases)+1)
    for x in cases {
        d:=state_fixture_entry(c,"state_parameters",x.name)
        p,status:=e.state_parameter_query(&idx,{d,x.position})
        if !testing.expectf(t,status==.Ready && p!=nil,"Missing %s[%d]",x.name,x.position) { continue }
        testing.expectf(t,p.effect==x.effect,"%s[%d] got %v, want %v",x.name,x.position,p.effect,x.effect)
        if !testing.expectf(t,len(p.uses)>0,"No evidence for %s",x.name) { continue }
        u:=p.uses[0]
        testing.expectf(t,u.kind==x.kind && u.reason==x.reason && parameter_path(u)==x.path,
            "%s[%d] got %v %v %s",x.name,x.position,u.kind,u.reason,parameter_path(u))
        testing.expect_value(t,u.conditional,x.name=="tuple")
        testing.expect_value(t,u.deferred,x.name=="later")
        if x.name=="promoted" || x.name=="implicit" {
            if testing.expect_value(t,len(u.path),2) {
                testing.expect_value(t,u.path[0].field.owner.name,"Wrapper")
                testing.expect_value(t,u.path[1].field.owner.name,"Cell")
            }
        }
        if x.name=="mixed" || x.name=="forward" && x.position==0 {
            trace:=e.state_parameter_explain(&idx,p.key,.Unknown)
            if testing.expect_value(t,len(trace.hops),2) {
                testing.expect_value(t,trace.hops[1].use.reason,e.State_Parameter_Reason.Return)
            }
        }
        if x.name=="compare" { testing.expect_value(t,len(p.uses),1+x.position) }
        if x.name=="shadow" { testing.expect_value(t,len(p.uses),1) }
    }
    unused,ok:=e.state_parameter_query(&idx,{state_fixture_entry(c,"state_parameters","select_target"),int(left)})
    testing.expect(t,ok==.Ready && unused.effect==.Read_Only && len(unused.uses)==0)
    _,invalid:=e.state_parameter_query(&idx,{state_fixture_entry(c,"state_parameters","scalar"),0})
    testing.expect_value(t,invalid,e.State_Query_Status.Invalid)
}

@test
state_parameter_inputs_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_parameters")
    cache:=e.index_cache_path(test_root(t,"parameter-inputs"))
    for left in ([2]bool{false,true}) {
        cfg:=e.Config{target="windows_amd64" if left else "linux_amd64"}
        if left { append(&cfg.defines,"LEFT=true") }
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_parameter_inputs(t,&c,left)
        cached:e.Catalog
        deferred:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&deferred)
        testing.expect(t,cached.syntax_pending && !deferred.stale)
        e.apply_catalog_syntax(&cached,&deferred)
        check_parameter_inputs(t,&cached,left)
    }
}

@test
state_parameter_uncertainty_and_lifetime :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"parameter-unknowns")
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),`package probe
T :: struct { x:int }
bad :: proc(a, b:^T) { a.missing = b.x }
`)==nil)
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c)
    d:=state_fixture_entry(&c,"probe","bad")
    key:=e.State_Parameter_Key{d,0}
    a,s:=e.state_parameter_query(&idx,key)
    testing.expect(t,s==.Ready && a.effect==.Unknown && len(a.uses)==1 && a.uses[0].reason==.Unresolved)
    b,status:=e.state_parameter_query(&idx,{d,1})
    testing.expect(t,status==.Ready && b.effect==.Read_Only)
    verify :: proc(t:^testing.T,i:^e.State_Index,k:e.State_Parameter_Key,want:e.State_Query_Status) {
        p,got:=e.state_parameter_query(i,k)
        testing.expect(t,p==nil && got==want)
    }
    other:=e.build_catalog(root,&e.Config{})
    verify(t,&idx,{state_fixture_entry(&other,"probe","bad"),0},.Invalid)
    stop:=true
    cancelled:=e.build_state_index(&c,{stop=&stop})
    verify(t,&cancelled,key,.Cancelled)
    c.syntax_pending=true
    verify(t,&idx,key,.Unavailable)
    c.syntax_pending=false; c.syntax_stale=true
    verify(t,&idx,key,.Stale)
}

@test
state_parameter_limit_and_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"parameter-scope")
    chain:="a"
    for _ in 0..<70 { chain=e.cat(chain,".next") }
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),e.cat(`package probe
Node :: struct { next:^Node, count:int }
limited :: proc(a,b:^Node) { `,chain,`.count = 1 }
inspect :: proc(a:^Node) -> int { return a.count }
`))==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"extra_test.odin"),`package probe
change :: proc(a:^Node) { a.count += 1 }
`)==nil)
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c)
    limited:=state_fixture_entry(&c,"probe","limited")
    for i in 0..<2 {
        p,status:=e.state_parameter_query(&idx,{limited,i})
        testing.expect(t,status==.Ready && p.effect==.Unknown && len(p.uses)>0 && p.uses[0].reason==.Incomplete)
    }
    other,s:=e.state_parameter_query(&idx,{state_fixture_entry(&c,"probe","inspect"),0})
    testing.expect(t,s==.Ready && other.effect==.Read_Only)
    key:=e.State_Parameter_Key{state_fixture_entry(&c,"probe","change"),0}
    _,absent:=e.state_parameter_query(&idx,key)
    testing.expect(t,absent!=.Ready)
    all:=e.build_state_index(&c,{include_tests=true})
    p,ready:=e.state_parameter_query(&all,key)
    testing.expect(t,ready==.Ready && p.effect==.Direct)
}

@test
state_published_paths_and_site_groups :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"parameter-publishing")
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),`package probe
Leaf :: struct { n:int }
Pair :: struct { left, right:Leaf }
first :: proc(p:^Pair) { p.left.n=1 }
second :: proc(q:^Pair) { q.left.n=2; q.right.n=3; q.left.n=4 }
`)==nil)
    c:=e.build_catalog(root,&e.Config{})
    profile:e.State_Build_Profile
    idx:=e.build_state_index(&c,{build_profile=&profile})
    first:=state_fixture_entry(&c,"probe","first")
    second:=state_fixture_entry(&c,"probe","second")
    a,_:=e.state_parameter_query(&idx,{first,0})
    b,_:=e.state_parameter_query(&idx,{second,0})
    if !testing.expect(t,idx.ready && a!=nil && b!=nil && len(a.uses)==1 && len(b.uses)==3) { return }
    testing.expect(t,raw_data(a.uses[0].path)==raw_data(b.uses[0].path))
    for u,i in b.uses { testing.expect_value(t,parameter_path(u),"right.n" if i==1 else "left.n") }
    ids:=e.state_accesses(&idx,{state_fixture_entry(&c,"probe","Leaf"),"n"})
    if !testing.expect(t,len(ids)==4 && len(idx.by_entry[first])==1 && len(idx.by_entry[second])==3) { return }
    paths:=[4]string{"p.left.n","q.left.n","q.right.n","q.left.n"}
    for id,i in ids {
        testing.expect_value(t,id,idx.by_entry[first][0] if i==0 else idx.by_entry[second][i-1])
        testing.expect_value(t,idx.sites[id].path,paths[i])
    }
}
