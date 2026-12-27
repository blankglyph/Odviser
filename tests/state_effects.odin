package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_effects"

// Independent oracle for the eventual parameter query. Positions are zero-based.
// The anchor names a unique source expression in the procedure, even if two
// formals contribute to that expression. Paths are relative to the formal.
Effect_Label :: enum { Direct, Indirect, Read_Only, Unknown }
Effect_Case :: struct {
    procedure:string,
    position:int,
    formal:string,
    label:Effect_Label,
    anchor,path,reason:string,
}
effect_cases := [?]Effect_Case{
    {"observe",0,"p",.Read_Only,"p.health","",""},
    {"unused",0,"p",.Read_Only,"p: ^Player","",""},
    {"change",0,"p",.Direct,"p.health += 1","health",""},
    {"restore",0,"p",.Direct,"p.health = 0","health",""},
    {"reset",0,"p",.Direct,"p^ = {}","^",""},
    {"choose",0,"a",.Direct,"a.health","health",""},
    {"choose",1,"b",.Read_Only,"b.health","",""},
    {"delayed",0,"p",.Direct,"p.health","health",""},
    {"element",0,"xs",.Direct,"xs[0]","[]",""},
    {"alias",0,"p",.Direct,"q.health","health",""},
    {"field_alias",0,"p",.Direct,"n^","health",""},
    {"copy_value",0,"p",.Read_Only,"q.health","",""},
    {"shared",0,"p",.Direct,"q.scores[0]","scores[]",""},
    {"rebind",0,"a",.Read_Only,"q := a","",""},
    {"rebind",1,"b",.Direct,"q.health","health",""},
    {"relay",0,"p",.Indirect,"change(q)","health",""},
    {"copy_call",0,"p",.Read_Only,"change(&q)","",""},
    {"forward",0,"p",.Read_Only,"observe(p)","",""},
    {"reorder",0,"a",.Read_Only,"b = a","",""},
    {"reorder",1,"b",.Indirect,"choose(b = a, a = b)","health",""},
    {"publish",0,"p",.Unknown,"escaped = p","","global escape"},
    {"opaque",0,"p",.Unknown,"f(p)","","unresolved callback"},
}

@test
state_effects_fixture_contract :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_effects"),&e.Config{})
    idx:=e.build_state_index(&c)
    testing.expect(t,idx.ready && !idx.incomplete && len(c.diagnostics)==0)
    for x,i in effect_cases {
        d:=state_fixture_entry(&c,"state_effects",x.procedure)
        if !testing.expectf(t,d!=nil && x.position<len(d.params),"Missing formal in %s",x.procedure) { continue }
        testing.expect_value(t,d.params[x.position].name,x.formal)
        span:=d.file.src[d.source.offset:d.source.end_offset]
        at:=strings.index(span,x.anchor)
        if !testing.expectf(t,at>=0 && at==strings.last_index(span,x.anchor),"Ambiguous or missing anchor in %s",x.procedure) { continue }
        testing.expect_value(t,x.reason!="",x.label==.Unknown)
        testing.expect_value(t,x.path!="",x.label==.Direct || x.label==.Indirect)
        for prior in effect_cases[:i] {
            testing.expect(t,prior.procedure!=x.procedure || prior.position!=x.position)
        }
        // Only direct sites exist in phase 0. A local copy can be a direct
        // field writer without being a mutation of the caller's parameter.
        if x.label==.Direct {
            found:=false
            for id in idx.by_entry[d] {
                s:=idx.sites[id]
                pos:=s.source.offset-d.source.offset
                if pos>=at && pos<at+len(x.anchor) && (s.kind==.Write || s.kind==.Read_Write) { found=true }
            }
            testing.expectf(t,found,"Missing write in %s at %s",x.procedure,x.anchor)
        }
    }
    owner:=state_fixture_entry(&c,"state_effects","Player")
    q:=e.state_query(&idx,e.State_Target{owner,"health"})
    testing.expect(t,q.status==.Ready && q.writers==8 && q.readers==4 && q.calls_untraced)
    for g in q.procedures {
        testing.expect(t,g.entry.name!="relay" && g.entry.name!="reorder")
    }
}

// These calls check observable behavior independently of State. A write
// followed by a restore is deliberately indistinguishable by final value.
@test
state_effects_runtime_controls :: proc(t:^testing.T) {
    scores:=[1]int{0}
    a:=fx.Player{health=7,scores=scores[:]}
    b:=fx.Player{health=3}
    fx.copy_value(&a); fx.copy_call(&a); fx.unused(&a)
    testing.expect(t,a.health==7 && fx.forward(&a)==7)
    fx.restore(&a)
    testing.expect_value(t,a.health,7)
    fx.shared(&a)
    testing.expect_value(t,scores[0],5)
    fx.element(a.scores)
    testing.expect_value(t,scores[0],3)
    fx.alias(&a); testing.expect_value(t,a.health,4)
    fx.field_alias(&a); testing.expect_value(t,a.health,1)
    fx.relay(&a); testing.expect_value(t,a.health,2)
    fx.delayed(&a,false); testing.expect_value(t,a.health,2)
    fx.delayed(&a,true); testing.expect_value(t,a.health,1)
    fx.rebind(&a,&b); testing.expect(t,a.health==1 && b.health==2)
    fx.reorder(&a,&b); testing.expect(t,a.health==1 && b.health==1)
    fx.opaque(&a,fx.change); testing.expect_value(t,a.health,2)
    fx.publish(&a); defer fx.escaped=nil
    testing.expect(t,fx.escaped==&a)
    fx.reset(&a); testing.expect(t,a.health==0 && len(a.scores)==0)
}
