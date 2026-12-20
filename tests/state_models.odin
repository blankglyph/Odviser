package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_models"

// Every tracked input in the fixture has an independent expected effect.
// A modeled use must also identify the operation and the original storage.
check_model_inputs :: proc(t:^testing.T,c:^e.Catalog,dependencies:=false) {
    profile:e.State_Parameter_Profile
    idx:=e.build_state_index(c,{include_dependencies=dependencies,parameter_profile=&profile})
    if !testing.expect(t,idx.ready) { return }
    Case :: struct {
        name:string, position:int, effect:e.State_Parameter_Effect,
        path:string, model:e.State_Model_Package, token:string,
    }
    cases:=[]Case{
        {"transfer",0,.Direct,"[]",.Builtin,"copy"},
        {"transfer",1,.Read_Only,"[]",.Builtin,"copy"},
        {"named",0,.Direct,"[]",.Builtin,"copy"},
        {"named",1,.Read_Only,"[]",.Builtin,"copy"},
        {"forward",0,.Indirect,"data[]",.Builtin,"copy"},
        {"forward",1,.Read_Only,"",.None,""},
        {"overlap",0,.Direct,"[:][]",.Builtin,"copy"},
        {"copy_ptrs",0,.Direct,"[]",.Builtin,"copy"},
        {"copy_ptrs",1,.Unknown,"",.None,""},
        {"retain",0,.Direct,"[]",.Slice,"fill"},
        {"retain",1,.Unknown,"",.None,""},
        {"same",0,.Read_Only,"[]",.Slice,"equal"},
        {"same",1,.Read_Only,"[]",.Slice,"equal"},
        {"has",0,.Read_Only,"[]",.Slice,"contains"},
        {"search",0,.Read_Only,"[]",.Bytes,"index_byte"},
        {"compare",0,.Read_Only,"[]",.Mem,"compare"},
        {"compare",1,.Read_Only,"[]",.Mem,"compare"},
        {"clone",0,.Read_Only,"[]",.Slice,"clone"},
        {"shallow",0,.Unknown,"",.None,""},
        {"reverse",0,.Direct,"[]",.Slice,"reverse"},
        {"sort",0,.Direct,"[]",.Slice,"sort"},
        {"clear_data",0,.Direct,"data[]",.Slice,"zero"},
        {"fill",0,.Direct,"data[:][]",.Slice,"fill"},
        {"swap",0,.Direct,"[]",.Slice,"swap_between"},
        {"swap",1,.Direct,"[]",.Slice,"swap_between"},
        {"local",0,.Read_Only,"",.None,""},
        {"shared",0,.Direct,"data[]",.Slice,"reverse"},
        {"view",0,.Read_Only,"",.None,""},
        {"returned",0,.Direct,"data[:][]",.Slice,"reverse"},
        {"delayed",0,.Direct,"data[]",.Slice,"swap"},
        {"increment",0,.Direct,"^",.None,""},
        {"nested",0,.Direct,"[]",.Slice,"fill"},
        {"nested",1,.Indirect,"^",.None,""},
        {"callback",0,.Unknown,"",.None,""},
        {"shadow",0,.Unknown,"",.None,""},
        {"shadow",1,.Unknown,"",.None,""},
        {"shadow_pkg",0,.Unknown,"",.None,""},
        {"raw",0,.Unknown,"",.None,""},
        {"push",0,.Direct,"^",.Builtin,"append_elem"},
        {"grow",0,.Direct,"items",.Builtin,"resize"},
        {"capacity",0,.Direct,"items",.Builtin,"reserve"},
        {"read",0,.Read_Only,"^",.Sync,"atomic_load"},
        {"write",0,.Direct,"counter",.Sync,"atomic_store"},
        {"increment_atomic",0,.Direct,"^",.Sync,"atomic_add"},
        {"load_ptr",0,.Unknown,"",.None,""},
        {"guard",0,.Direct,"lock",.Sync,"mutex_lock"},
    }
    if !dependencies {
        testing.expect_value(t,len(idx.parameters),len(cases))
        testing.expect_value(t,profile.model_reads,11)
        testing.expect_value(t,profile.model_writes,25)
    }
    for x in cases {
        d:=state_fixture_entry(c,"state_models",x.name)
        key:=e.State_Parameter_Key{d,x.position}
        p,status:=e.state_parameter_query(&idx,key)
        if !testing.expectf(t,status==.Ready,"%s[%d] unavailable",x.name,x.position) { continue }
        if !testing.expectf(t,p.effect==x.effect,"%s[%d] got %v, want %v",x.name,x.position,p.effect,x.effect) { continue }
        testing.expectf(t,(p.proof[.Unknown].use!=0)==(x.effect==.Unknown),"%s[%d] gap",x.name,x.position)
        if x.effect==.Unknown {
            trace:=e.state_parameter_explain(&idx,key,.Unknown)
            if testing.expect(t,len(trace.hops)>0) {
                u:=trace.hops[len(trace.hops)-1].use
                testing.expectf(t,u.model==.None && u.reason==.Call,"%s unexpected gap %v",x.name,u.reason)
            }
            continue
        }
        u:^e.State_Parameter_Use
        owner:=d
        if x.effect==.Read_Only {
            if x.model==.None { continue }
            if !testing.expect_value(t,len(p.uses),1) { continue }
            u=&p.uses[0]
            testing.expect(t,u.kind==.Read && parameter_path(u^)==x.path)
        } else {
            trace:=e.state_parameter_explain(&idx,key,x.effect)
            if !testing.expect_value(t,len(trace.hops),1+int(x.effect==.Indirect)) { continue }
            last:=trace.hops[len(trace.hops)-1]
            owner=last.parameter.key.entry; u=last.use
            path:=parameter_path({path=trace.path[:]})
            testing.expectf(t,path==x.path,"%s[%d] got path %s, want %s",x.name,x.position,path,x.path)
            if x.name=="delayed" { testing.expect(t,u.via_alias && u.deferred) }
            if x.name=="returned" { testing.expect(t,u.returned.argument!=0) }
        }
        testing.expect_value(t,u.model,x.model)
        if x.model!=.None { testing.expect_value(t,e.source_slice(owner.file,u.token),x.token) }
    }
    // No library model may synthesize a direct field assignment.
    owner:=state_fixture_entry(c,"state_models","Box")
    q:=e.state_query(&idx,e.State_Target{owner,"data"})
    testing.expect(t,q.status==.Ready && q.writers==0)
}

@test
state_models_cold_and_reattached :: proc(t:^testing.T) {
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=e.absolute_path("tests/fixtures/state_models")
        cache:=e.index_cache_path(test_root(t,"model-inputs"))
        cfg:=e.Config{target=target,odin_root=ODIN_ROOT}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_model_inputs(t,&c)
        if target=="linux_amd64" { check_model_inputs(t,&c,true) }
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_model_inputs(t,&cached)
    }
}

@test
state_model_runtime :: proc(t:^testing.T) {
    src:=[4]int{4,3,2,1}
    dst:=[4]int{}
    b:=fx.Box{fixed=src,data=dst[:]}
    defer delete(b.items)
    fx.named(dst[:],src[:])
    testing.expect(t,fx.same(dst[:],src[:]) && fx.has(dst[:]))
    fx.clone(src[:]); fx.local(&b)
    testing.expect(t,b.fixed==src && src==[4]int{4,3,2,1})
    fx.shared(&b); testing.expect(t,dst==[4]int{1,2,3,4})
    fx.returned(&b); testing.expect(t,dst==[4]int{1,4,3,2})
    fx.delayed(&b); testing.expect(t,dst==[4]int{4,1,3,2})
    fx.fill(&b); testing.expect(t,dst==[4]int{4,8,8,8})
    fx.forward(&b,src[:]); fx.overlap(dst[:])
    testing.expect(t,dst==[4]int{4,4,3,2})
    fx.sort(dst[:]); testing.expect(t,dst==[4]int{2,3,4,4})
    fx.clear_data(&b); testing.expect(t,dst==[4]int{})
    fx.nested(dst[:],&b.counter); testing.expect(t,dst==[4]int{1,1,1,1} && b.counter==1)
    fx.capacity(&b); fx.grow(&b); fx.push(&b.items)
    testing.expect(t,cap(b.items)>=16 && len(b.items)==4 && b.items[3]==9)
    fx.write(&b); fx.increment_atomic(&b.counter); fx.guard(&b)
    testing.expect_value(t,fx.read(&b.counter),6)
    pointers:=[1]^fx.Box{&b}
    targets:[1]^fx.Box
    fx.copy_ptrs(targets[:],pointers[:])
    targets[0].counter=7
    testing.expect_value(t,pointers[0].counter,7)
    fx.shallow(pointers[:]); testing.expect_value(t,b.counter,1)
}
