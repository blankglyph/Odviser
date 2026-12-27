package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
state_query_selects_unused_declaration :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_query"),&e.Config{})
    idx:=e.build_state_index(&c)
    unused:=state_fixture_entry(&c,"state_query","Unused")
    if !testing.expect(t,unused!=nil) { return }
    offset:=strings.index(unused.file.src,"never")
    target,ok:=e.state_target_at(&idx,unused.source.file,offset)
    testing.expect(t,ok && target==e.State_Target{unused,"never"})
    result:=e.state_query(&idx,e.State_Token{unused.source.file,offset})
    testing.expect(t,result.status==.Ready && len(result.occurrences)==0)
    testing.expect_value(t,result.empty_message,"No direct writes found in this scope")
    read:=e.state_query(&idx,e.State_Target{unused,"first"})
    testing.expect(t,read.readers==1 && read.writers==0 && read.empty_message==result.empty_message)
    invalid:=e.state_query(&idx,e.State_Target{unused,"absent"})
    testing.expect(t,invalid.status==.Invalid && invalid.empty_message=="")
    testing.expect(t,e.state_query(&idx,e.State_Token{unused.source.file,offset+1}).status==.Invalid)
}

@test
state_query_groups_exact_operations :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    cache:=e.index_cache_path(test_root(t,"state-query-cache"))
    for pass in 0..<2 {
        c:=e.build_catalog(e.absolute_path("tests/fixtures/state_query"),&e.Config{target="linux_amd64"},cache_path=cache)
        idx:=e.build_state_index(&c)
        state:=state_fixture_entry(&c,"state_query","State")
        if !testing.expect(t,state!=nil && !idx.incomplete) { return }
        key:=e.State_Target{state,"mode"}
        result:=e.state_query(&idx,key)
        testing.expect(t,result.status==.Ready && result.scope_label=="All instances" && result.calls_untraced)
        testing.expect(t,result.writers==2 && result.readers==2 && result.empty_message=="")
        testing.expect(t,len(result.package_initialization.indices)==1 && result.package_initialization.indices[0]==0)
        if !testing.expect_value(t,len(result.procedures),4) { return }
        Expected :: struct { name:string, sites,writes,reads:int }
        for want,i in ([]Expected{{"edit",4,3,1},{"touch",1,0,0},{"inspect",2,0,2},{"reset",5,4,0}}) {
            group:=result.procedures[i]
            testing.expect(t,group.entry.name==want.name && len(group.indices)==want.sites &&
                group.writes==want.writes && group.reads==want.reads)
            for pos in group.indices { testing.expect(t,result.occurrences[pos].site.entry==group.entry) }
        }
        if !testing.expect_value(t,len(result.occurrences),13) { return }
        for row,i in result.occurrences {
            s:=row.site
            testing.expect(t,row.confidence==.Resolved && s==&idx.sites[row.id] && (i==0 || row.id>result.occurrences[i-1].id))
            testing.expect_value(t,row.evidence==.Whole_Value,i==2 || i==10 || i==11)
            testing.expect_value(t,s.conditional,i==8 || i==9)
            testing.expect_value(t,s.deferred,i==10)
            if row.evidence==.Direct {
                src:=s.source
                hit:=e.state_query(&idx,e.State_Token{src.file,src.offset})
                testing.expect(t,hit.status==.Ready && hit.target==key && len(hit.occurrences)==13)
            }
            switch i {
            case 0: testing.expect(t,s.kind==.Initialize && row.rhs=="8")
            case 1: testing.expect(t,s.kind==.Read_Write && row.op=="+=" && row.rhs=="1" && s.root==.Parameter)
            case 2: testing.expect(t,s.kind==.Write && s.path=="s^" && row.rhs=="{}" && s.root==.Parameter)
            case 3: testing.expect(t,s.kind==.Write && s.root==.Local && row.rhs=="2")
            case 4,5: testing.expect(t,s.kind==.Address)
            case 6,7: testing.expect(t,s.kind==.Read)
            case 8,9: testing.expect(t,s.root==.Global && row.rhs==("3" if i==8 else "4"))
            case 11: testing.expect(t,row.rhs=="State{mode = 5}")
            case 12: testing.expect(t,s.kind==.Initialize && row.rhs=="5")
            }
        }
        // The second identifier shares its declaration statement with state.
        // Stores to other.mode don't rebind other.
        token:=e.State_Token{state.source.file,strings.index(state.file.src,"other:")}
        binding:=e.state_query(&idx,token)
        if testing.expect(t,binding.status==.Ready && len(binding.occurrences)==2) {
            testing.expect(t,binding.scope_label=="Global binding" && binding.target.owner.name=="other")
            testing.expect(t,binding.writers==1 && binding.readers==0 && len(binding.package_initialization.indices)==1)
            testing.expect(t,binding.occurrences[1].evidence==.Direct && binding.occurrences[1].site.deferred)
        }
    }
}

@test
state_query_separates_possible_destinations_and_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"state-query-gaps")
    _=os.write_entire_file(e.join_path(root,"main.odin"),`package probe
A :: struct { mode, clean:int }
B :: struct { mode:int }
Both :: struct { using a:A, using b:B }
duplicate: int
duplicate: int
global: int
pos :: proc() -> B { return B{global} }
bad :: proc(x:^Both, y:^Missing) {
    x.mode = 1
    y.mode, x.a.mode = y.mode, 2
    y.other = 3
    _ = y.clean
}
`)
    _=os.write_entire_file(e.join_path(root,"test_test.odin"),"package probe\nTest :: struct { n:int }\ncheck :: proc(a:^A) { a.mode = 7 }\n")
    _=os.write_entire_file(e.join_path(root,"skip.odin"),"package probe\nomit :: proc(a:^A) { a.mode = 8 }\n")
    c:=e.build_catalog(root,&e.Config{exclusions={paths=[]string{"skip.odin"}},target="linux_amd64"})
    idx:=e.build_state_index(&c)
    a:=state_fixture_entry(&c,"probe","A")
    if !testing.expect(t,a!=nil && idx.incomplete) { return }
    result:=e.state_query(&idx,e.State_Target{a,"mode"})
    testing.expect(t,result.status==.Ready && result.writers==1 && len(result.occurrences)==1)
    testing.expect(t,result.unresolved_destinations==3 && len(result.possible_destinations)==2)
    testing.expect(t,len(result.project_gaps)>=5 && len(result.scope.excluded)==1 && !result.scope.include_tests)
    testing.expect(t,result.project_incomplete)
    for candidate in result.possible_destinations {
        gap:=candidate.gap
        testing.expect(t,candidate.confidence==.Possible)
        testing.expect(t,gap.destination=="mode" && gap.source.column==7 && gap.entry.name=="bad")
    }
    clean:=e.state_query(&idx,e.State_Target{a,"clean"})
    testing.expect(t,len(clean.possible_destinations)==0 && len(clean.project_gaps)==len(result.project_gaps))
    testing.expect(t,e.state_query(&idx,e.State_Target{state_fixture_entry(&c,"probe","Both"),"mode"}).status==.Ambiguous)
    testing.expect(t,e.state_query(&idx,e.State_Target{state_fixture_entry(&c,"probe","duplicate"),""}).status==.Ambiguous)
    // The positional field initializer and a global read share a token.
    token:=e.State_Token{a.source.file,strings.index(a.file.src,"global}")}
    testing.expect(t,e.state_query(&idx,token).status==.Ambiguous)
    test_key:=e.State_Target{state_fixture_entry(&c,"probe","Test"),"n"}
    testing.expect(t,e.state_query(&idx,test_key).status==.Excluded)
    with_tests:=e.build_state_index(&c,{include_tests=true})
    all:=e.state_query(&with_tests,e.State_Target{a,"mode"})
    testing.expect(t,all.scope.include_tests && all.writers==2 && e.state_query(&with_tests,test_key).status==.Ready)
}

@test
state_query_requires_attached_generation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_access")
    c:=e.build_catalog(root,&e.Config{target="windows_amd64"})
    idx:=e.build_state_index(&c)
    key:=e.State_Target{state_fixture_entry(&c,"model","Alias"),"mode"}
    promoted:=e.state_query(&idx,e.State_Target{state_fixture_entry(&c,"state_access","Editor"),"mode"})
    result:=e.state_query(&idx,key)
    testing.expect(t,result.status==.Ready && result.target==promoted.target && len(result.occurrences)==21)
    testing.expect(t,!result.project_incomplete && result.calls_untraced && result.unbound_stores>0)
    testing.expect(t,result.target.owner==state_fixture_entry(&c,"model","Content"))
    other:=e.build_catalog(root,&e.Config{})
    foreign_key:=e.State_Target{state_fixture_entry(&other,"model","Content"),"mode"}
    testing.expect(t,e.state_query(&idx,foreign_key).status==.Invalid)
    stop:=true
    stopped:=e.build_state_index(&c,{stop=&stop})
    testing.expect(t,e.state_query(&stopped,key).status==.Cancelled)
    c.syntax_pending=true
    pending:=e.build_state_index(&c)
    testing.expect(t,e.state_query(&idx,key).status==.Unavailable)
    c.syntax_pending=false
    testing.expect(t,e.state_query(&pending,key).status==.Unavailable)
    c.syntax_stale=true
    testing.expect(t,e.state_query(&idx,key).status==.Stale)
}

@test
state_query_keeps_same_named_writers_and_excludes_callers :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_query"),&e.Config{})
    idx:=e.build_state_index(&c)
    result:=e.state_query(&idx,e.State_Target{state_fixture_entry(&c,"model","Task"),"state"})
    testing.expect(t,result.writers==3 && result.readers==1 && result.calls_untraced)
    key:=e.State_Parameter_Key{state_fixture_entry(&c,"state_query","wake_sleepers"),0}
    examples:=e.state_field_examples(&idx,result.target)
    if testing.expect_value(t,len(examples.examples),1) {
        hops:=examples.examples[0].hops
        testing.expect(t,len(hops)==2 && hops[0].parameter.key==key &&
            hops[1].parameter.key.entry==state_fixture_entry(&c,"model","wake"))
    }
    p,status:=e.state_parameter_query(&idx,key)
    if testing.expect(t,status==.Ready && p.effect==.Indirect) {
        trace:=e.state_parameter_explain(&idx,key,.Indirect)
        if testing.expect_value(t,len(trace.hops),2) {
            first,last:=trace.hops[0],trace.hops[1]
            testing.expect(t,first.use.conditional && e.source_slice(key.entry.file,first.call)=="m.wake(task)")
            testing.expect(t,last.parameter.key.entry==state_fixture_entry(&c,"model","wake"))
            testing.expect(t,last.use.kind==.Write && e.source_slice(last.parameter.key.entry.file,last.use.token)=="state")
            testing.expect_value(t,parameter_path({path=trace.path[:]}),"state")
        }
    }
    if !testing.expect(t,len(result.procedures)==4 && len(result.occurrences)==4) { return }
    for group,i in result.procedures {
        row:=result.occurrences[i]
        testing.expect(t,len(group.indices)==1 && group.indices[0]==i)
        switch group.entry.name {
        case "wake": testing.expect(t,group.writes==1 && row.rhs==".Ready")
        case "notify_exit": testing.expect(t,group.writes==1 && row.rhs==".Exited")
        case "wake_sleepers": testing.expect(t,group.writes==0 && group.reads==1)
        case: testing.expectf(t,false,"Unexpected group %s",group.entry.name)
        }
    }
}
