package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"
import fx "fixtures/state_contracts"

check_state_contracts :: proc(t:^testing.T,c:^e.Catalog,windows:bool) {
    idx:=e.build_state_index(c)
    Case :: struct {
        procedure:string, position,line:int, status:e.State_Contract_Status, effect:e.State_Parameter_Effect,
    }
    cases:=[]Case{
        {"pair",0,9,.Verified,.Read_Only}, {"pair",1,9,.Violated,.Direct},
        {"indirect",0,12,.Violated,.Indirect}, {"unknown",0,15,.Unverified,.Unknown},
        {"slices",0,18,.Violated,.Direct}, {"borrow",0,21,.Verified,.Read_Only},
        {"caller",0,24,.Violated,.Direct}, {"mixed",0,27,.Violated,.Direct},
        {"copied",0,30,.Verified,.Read_Only},
        {"guarded",0,34,.Violated if windows else .Verified,.Direct if windows else .Read_Only},
    }
    if !testing.expect_value(t,len(idx.contracts),len(cases)) { return }
    for x,i in cases {
        d:=state_fixture_entry(c,"state_contracts",x.procedure)
        key:=e.State_Parameter_Key{d,x.position}
        check,status:=e.state_contract_query(&idx,key)
        if !testing.expectf(t,status==.Ready && check==&idx.contracts[i],"Missing contract %s[%d]",x.procedure,x.position) { continue }
        testing.expect_value(t,check.name,d.params[x.position].name)
        testing.expect_value(t,check.source.line,x.line)
        testing.expect(t,strings.has_prefix(d.file.src[check.source.offset:check.source.end_offset],"// odviser:readonly "))
        testing.expect_value(t,check.status,x.status)
        p,_:=e.state_parameter_query(&idx,key)
        testing.expect_value(t,p.effect,x.effect)
        if x.procedure=="borrow" { testing.expect(t,p.returns_alias) }
        if x.procedure=="mixed" { testing.expect(t,p.proof[.Unknown].use!=0) }
    }
    // A promise does not turn an opaque or mutating procedure into a pure one.
    for name in ([]string{"mutating_caller","opaque_caller"}) {
        key:=e.State_Parameter_Key{state_fixture_entry(c,"state_contracts",name),0}
        check,status:=e.state_contract_query(&idx,key)
        testing.expect(t,status==.Ready && check==nil)
        p,_:=e.state_parameter_query(&idx,key)
        testing.expect_value(t,p.effect,.Indirect if name=="mutating_caller" else .Unknown)
    }
    report,ok:=e.state_contract_report(&idx)
    testing.expect(t,!ok && strings.contains(report,"state_contracts.relay Call via alias") &&
        strings.contains(report,"state_contracts.store Read_Write") && strings.contains(report,"Unknown (Call)") &&
        strings.contains(report,"builtin.copy"))
    testing.expect_value(t,idx.contract_counts[.Verified],3 if windows else 4)
    testing.expect_value(t,idx.contract_counts[.Violated],6 if windows else 5)
}

@test
state_contracts_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/state_contracts")
    cache:=e.index_cache_path(test_root(t,"contracts"))
    for windows in ([2]bool{false,true}) {
        cfg:=e.Config{target="windows_amd64" if windows else "linux_amd64"}
        c:=e.build_catalog(root,&cfg,cache_path=cache)
        check_state_contracts(t,&c,windows)
        cached:e.Catalog
        syntax:e.Catalog_Syntax
        e.build_catalog_into(&cached,root,&cfg,nil,cache,&syntax)
        testing.expect(t,cached.syntax_pending && !syntax.stale)
        e.apply_catalog_syntax(&cached,&syntax)
        check_state_contracts(t,&cached,windows)
    }
}

@test
state_contracts_across_attributes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"contract-attributes")
    cache:=e.index_cache_path(test_root(t,"contract-attributes-cache"))
    src :: `package probe
// odviser:readonly a
@(private)
// odviser:readonly b
both :: proc(a,b:^int) { a^ = b^ }
// odviser:readonly p
@(private)
// This comment must not hide the contract.
helper :: proc(p:^int) { p^=1 }
// odviser:readonly p
@(private)
// odviser:readonly p
duplicate :: proc(p:^int) { _=p^ }
v :: 2 // odviser:readonly p
@(private)
// Documentation
trailing :: proc(p:^int) { p^=v }
// odviser:readonly p

@(private)
// Documentation
detached :: proc(p:^int) { p^=1 }
`
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),src)==nil)
    cfg:=e.Config{}
    for cached in ([2]bool{false,true}) {
        c:e.Catalog; syntax:e.Catalog_Syntax
        e.build_catalog_into(&c,root,&cfg,nil,cache,&syntax if cached else nil)
        if cached {
            testing.expect(t,c.syntax_pending && !syntax.stale)
            e.apply_catalog_syntax(&c,&syntax)
        }
        idx:=e.build_state_index(&c)
        report,ok:=e.state_contract_report(&idx)
        if !testing.expectf(t,!ok && len(idx.contracts)==5,"%s",report) { return }
        for line,i in ([5]int{2,4,6,10,12}) { testing.expect_value(t,idx.contracts[i].source.line,line) }
        testing.expect(t,idx.contracts[0].status==.Violated && idx.contracts[1].status==.Verified &&
            idx.contracts[2].status==.Violated && idx.contracts[3].status==.Verified &&
            idx.contracts[4].problem=="Duplicate read-only contract")
    }
}

@test
state_contracts_reject_invalid_project_target :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_contracts"),&e.Config{target="no_such_target"})
    idx:=e.build_state_index(&c)
    testing.expect(t,!idx.ready && idx.incomplete && len(idx.parameters)==0 && len(idx.contracts)==0)
    review:=e.state_project_contracts(&idx)
    testing.expect(t,strings.contains(review.problem,"no_such_target") && len(review.contracts)==0)
    _,status:=e.state_parameter_query(&idx,{state_fixture_entry(&c,"state_contracts","guarded"),0})
    testing.expect_value(t,status,e.State_Query_Status.Unavailable)
    report,ok:=e.state_contract_report(&idx)
    testing.expect(t,!ok && strings.contains(report,"Unsupported Odin target") && !strings.contains(report,"Verified"))
}

@test
state_contracts_invalid_and_unavailable :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"invalid-contracts")
    src :: `package probe
// odviser:readonly p, p
// odviser:readonly z, i, _
dup :: proc(p:^int,i:int) {}
// odviser:readonly
empty :: proc(p:^int) {}
// odviser:readonly(p)
bad :: proc(p:^int) {}
// odviser:readonly missing
number :: 1
// odviser:readonly p

detached :: proc(p:^int) {}
/* // odviser:readonly p */
block :: proc(p:^int) {}
literal :: proc(p:^int) {
    _ = "// odviser:readonly p"
    // odviser:readonly p
    p^ += 1
}
foreign import c "system:c"
foreign c {
    // odviser:readonly p
    native :: proc(p:^int) ---
}
`
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),src)==nil)
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c)
    if !testing.expect(t,len(idx.contracts)==9 && idx.contract_counts[.Invalid]==7 &&
        idx.contract_counts[.Verified]==1 && idx.contract_counts[.Unverified]==1) { return }
    testing.expect(t,idx.contracts[1].problem=="Duplicate read-only contract" &&
        idx.contracts[2].problem=="No such input parameter" && idx.contracts[8].problem=="Procedure body unavailable")
    key:=idx.contracts[0].key
    _,status:=e.state_contract_query(&idx,{key.entry,1})
    testing.expect(t,status==.Invalid)
    c.syntax_pending=true
    _,status=e.state_contract_query(&idx,key)
    testing.expect(t,status==.Unavailable)
    c.syntax_pending=false; c.syntax_stale=true
    _,status=e.state_contract_query(&idx,key)
    testing.expect(t,status==.Stale)
    _,ok:=e.state_contract_report(&idx)
    testing.expect(t,!ok)
    c.syntax_stale=false
    stop:=true
    stopped:=e.build_state_index(&c,{stop=&stop})
    _,status=e.state_contract_query(&stopped,key)
    testing.expect(t,status==.Cancelled && len(stopped.contracts)==0)
}

@test
state_contracts_parser_recovery :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"contract-recovery")
    cache:=e.index_cache_path(test_root(t,"contract-recovery-cache"))
    // Odin's tooling parser recovers inside the struct and may return
    // success without publishing the annotated procedure.
    broken :: `package probe
Missing_Brace :: struct {
// odviser:readonly p
set :: proc(p:^int) { p^=1 }
`
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package probe\n")==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"bad_windows.odin"),broken)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"bad_test.odin"),broken)==nil)
    for windows in ([2]bool{false,true}) {
        cfg:=e.Config{target="windows_amd64" if windows else "linux_amd64"}
        for cached in ([2]bool{false,true}) {
            c:e.Catalog
            syntax:e.Catalog_Syntax
            e.build_catalog_into(&c,root,&cfg,nil,cache,&syntax if cached else nil)
            if cached {
                testing.expect(t,c.syntax_pending && !syntax.stale)
                e.apply_catalog_syntax(&c,&syntax)
            }
            for tests in ([2]bool{false,true}) {
                idx:=e.build_state_index(&c,{include_tests=tests})
                report,ok:=e.state_contract_report(&idx)
                testing.expect_value(t,ok,!windows && !tests)
                testing.expect_value(t,strings.contains(report,"bad_test.odin"),tests)
                testing.expect_value(t,strings.contains(report,"bad_windows.odin"),windows)
            }
        }
    }
}

@test
state_contracts_runtime :: proc(t:^testing.T) {
    a,b:=fx.Row{value=3},fx.Row{}
    fx.pair(&a,&b)
    testing.expect(t,a.value==3 && b.value==3)
    fx.mutating_caller(&b)
    testing.expect_value(t,b.value,4)
    n:=fx.borrow(&b)
    testing.expect(t,n==&b.value && b.value==4)
    fx.caller(&b)
    testing.expect_value(t,b.value,3)
}

@test
state_contracts_follow_scope_and_limits :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"contract-scope")
    library:=test_root(t,"contract-library")
    model:=e.join_path(library,"model")
    testing.expect(t,os.make_directory(model)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(model,"model.odin"),`package model
// odviser:readonly n
put :: proc(n:^int) { n^=1 }
`)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"test_test.odin"),`package probe
// odviser:readonly p
test_only :: proc(p:^int) { _=p^ }
`)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),`package probe
import m "deps:model"
Row :: struct { next:^Row, value:int }
// odviser:readonly p
wrap :: proc(p:^Row) { m.put(&p.value) }
// odviser:readonly p
deep :: proc(p:^Row) { q:=p.next.next; _=q.value }
when ODIN_OS == .Linux {
    // odviser:readonly n
    selected :: proc(n:^int) { _=n^ }
} else {
    // odviser:readonly n
    selected :: proc(n:^int) { n^=1 }
}
`)==nil)
    cfg:=e.Config{target="linux_amd64"}
    append(&cfg.collections,e.Collection{name="deps",path=library})
    c:=e.build_catalog(root,&cfg)
    for deps in ([2]bool{false,true}) {
        for tests in ([2]bool{false,true}) {
            idx:=e.build_state_index(&c,{include_tests=tests,include_dependencies=deps,alias_depth=1})
            testing.expect_value(t,len(idx.contracts),3+int(tests)+int(deps))
            testing.expect_value(t,idx.contract_counts[.Verified],1+int(tests))
            testing.expect_value(t,idx.contract_counts[.Violated],2*int(deps))
            for check in idx.contracts {
                switch check.key.entry.name {
                case "wrap": testing.expect_value(t,check.status,.Violated if deps else .Unverified)
                case "deep": testing.expect_value(t,check.status,.Unverified)
                case "test_only": testing.expect(t,tests && check.status==.Verified)
                case "put": testing.expect(t,deps && check.status==.Violated)
                case "selected": testing.expect(t,check.status==.Verified)
                case: testing.expect(t,false)
                }
            }
        }
    }
}
