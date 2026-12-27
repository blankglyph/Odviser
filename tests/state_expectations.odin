package acceptance

import "base:intrinsics"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
state_saved_input_contracts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"saved-inputs")
    path:=e.join_path(root,"main.odin")
    src :: `package sample
Row :: struct { n:int }
read :: proc(i:int,r:^Row) { _=r.n }
write :: proc(v:^int) { v^+=1 }
helper :: proc(r:^Row) { q:=r; write(&q.n) }
call :: proc(r:^Row) { helper(r) }
callback :: proc(r:^Row, f:proc(^Row)) { f(r) }
// odviser:readonly p
marked :: proc(p:^int) { p^=3 }
`
    testing.expect(t,os.write_entire_file(path,src)==nil)
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c)
    baseline:=e.state_project_contracts(&idx)
    testing.expect(t,baseline.problem=="" && len(baseline.contracts)==1 && !os.exists(e.state_expectations_path(root)))
    Case :: struct { name:string, position:int, status:e.State_Contract_Status }
    cases:=[]Case{{"read",1,.Verified},{"helper",0,.Violated},{"call",0,.Violated},{"callback",0,.Unverified},{"marked",0,.Violated}}
    for it in cases {
        key:=e.State_Parameter_Key{state_fixture_entry(&c,"sample",it.name),it.position}
        p,ready:=e.state_parameter_query(&idx,key)
        if !testing.expect(t,ready==.Ready) { return }
        item,ok:=e.state_expectation(&c,p)
        testing.expect(t,ok && item.file=="main.odin" && item.input==it.position+1)
        testing.expect_value(t,e.save_state_expectation(root,{},item,true),"")
        testing.expect_value(t,e.save_state_expectation(root,{},item,true),"")
    }
    view:=e.state_project_contracts(&idx)
    if !testing.expectf(t,view.problem=="" && len(view.contracts)==5 && len(view.saved)==5,"Review %s",view.problem) { return }
    for it in cases {
        key:=e.State_Parameter_Key{state_fixture_entry(&c,"sample",it.name),it.position}
        p,_:=e.state_parameter_query(&idx,key)
        check,saved:=e.state_review_input(&view,p)
        if !testing.expect(t,saved && check!=nil) { continue }
        testing.expect_value(t,check.status,it.status)
        testing.expect_value(t,p.contract!=0,it.name=="marked")
        if it.name=="read" { testing.expect_value(t,check.source,p.binding) }
        if it.name=="marked" { testing.expect_value(t,check.source.line,8) }
    }
    report,ok:=e.state_contract_report(&idx)
    testing.expect(t,!ok && strings.contains(report,"sample.helper Call via alias") &&
        strings.contains(report,"sample.callback Unknown (Call)") && strings.contains(report,"sample.write Read_Write") &&
        strings.contains(report,"contracts=5 verified=1 violated=3 unverified=1 invalid=0"))
    testing.expect(t,len(idx.contracts)==1 && idx.contract_counts[.Violated]==1)
    for _,item in view.saved { testing.expect_value(t,e.save_state_expectation(root,{},item^,false),"") }
    empty,err:=e.read_state_expectations(root)
    testing.expect(t,err=="" && len(empty)==0)
    restored:=e.state_project_contracts(&idx)
    testing.expect(t,len(restored.contracts)==1 && restored.counts[.Violated]==1 && len(restored.saved)==0)
    data,_:=os.read_entire_file(path,context.allocator)
    testing.expect_value(t,string(data),src)
}

@test
state_saved_identity_and_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"saved-scope")
    cache:=e.index_cache_path(test_root(t,"saved-cache"))
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),`package probe
when ODIN_OS == .Windows {
    check :: proc(p:^int) { p^=1 }
} else {
    check :: proc(p:^int) { _=p^ }
}
when ODIN_OS == .Linux {
    linux :: proc(p:^int) { _=p^ }
}
moved :: proc(old,p:^int) {}
renamed :: proc(q:^int) {}
scalar :: proc(p:int) {}
`)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"a_test.odin"),"package probe\ntest :: proc(p:^int) { p^=2 }\n")==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"more_linux.odin"),"package probe\nextra :: proc(p:^int) {}\n")==nil)
    for name in ([]string{"check","linux","moved","renamed","scalar","gone","test","extra"}) {
        file:="a_test.odin" if name=="test" else "more_linux.odin" if name=="extra" else "main.odin"
        testing.expect_value(t,e.save_state_expectation(root,{}, {file,"probe",name,"p",1},true),"")
    }
    testing.expect_value(t,e.save_state_expectation(root,{}, {"main.odin","other","check","p",1},true),"")
    testing.expect_value(t,e.save_state_expectation(root,{}, {"missing.odin","probe","check","p",1},true),"")
    for windows in ([2]bool{false,true}) {
        cfg:=e.Config{target="windows_amd64" if windows else "linux_amd64"}
        for cached in ([2]bool{false,true}) {
            c:e.Catalog; syntax:e.Catalog_Syntax
            e.build_catalog_into(&c,root,&cfg,nil,cache,&syntax if cached else nil)
            if cached {
                testing.expect(t,c.syntax_pending && !syntax.stale)
                e.apply_catalog_syntax(&c,&syntax)
            }
            for tests in ([2]bool{false,true}) {
                idx:=e.build_state_index(&c,{include_tests=tests})
                view:=e.state_project_contracts(&idx)
                testing.expect_value(t,view.problem,"")
                testing.expect_value(t,view.counts[.Invalid],6)
                testing.expect_value(t,view.counts[.Verified],0 if windows else 3)
                testing.expect_value(t,view.counts[.Violated],int(tests)+int(windows))
                testing.expect_value(t,view.skipped,2*int(windows)+int(!tests))
                report,ok:=e.state_contract_report(&idx)
                testing.expect(t,!ok && strings.contains(report,"Invalid probe.moved(p)") &&
                    strings.contains(report,"missing.odin Invalid probe.check(p)"))
                stop:=true
                testing.expect_value(t,e.state_project_contracts(&idx,&stop).problem,"Cancelled")
                c.syntax_stale=true
                testing.expect(t,e.state_project_contracts(&idx).problem!="")
                c.syntax_stale=false
            }
        }
    }
}

@test
state_saved_input_scope :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"saved-input-scope")
    cache_test_write(t,root,"main.odin","package probe\n")
    cache_test_write(t,root,"hidden.odin","package probe\nread :: proc(p:^int) { _=p^ }\n")
    cache_test_write(t,root,".gitignore","hidden.odin\n")
    item:=e.State_Expectation{"hidden.odin","probe","read","p",1}
    testing.expect_value(t,e.save_state_expectation(root,{},item,true),"")
    cfg:=e.Config{}
    check :: proc(t:^testing.T,root:string,cfg:^e.Config,skipped,verified,invalid:int) {
        c:=e.build_catalog(root,cfg)
        idx:=e.build_state_index(&c)
        review:=e.state_project_contracts(&idx)
        testing.expect_value(t,review.skipped,skipped)
        testing.expect_value(t,review.counts[.Verified],verified)
        testing.expect_value(t,review.counts[.Invalid],invalid)
        report,ok:=e.state_contract_report(&idx)
        testing.expect(t,ok==(invalid==0) && strings.contains(report,"saved_outside_scope=1")==(skipped==1))
    }
    when intrinsics.type_has_field(e.Analysis_Exclusions,"include_git_ignored") {
        // A custom TMPDIR can be inside an ignored build directory. Use a
        // separate worktree so only this fixture's ignore rules apply.
        c:=e.Catalog{root=root}
        inputs:=e.C_Inputs{catalog=&c}
        probes:=e.c_probes(&inputs)
        if git:=e.c_tool(&probes,"git"); git!="" {
            _=e.c_probe(&probes,git,{"init","-q","--template=",root})
            check(t,root,&cfg,1,0,0)
        }
        cfg.exclusions.include_git_ignored=true
    }
    check(t,root,&cfg,0,1,0)
    cfg.exclusions.paths=[]string{"./hidden.odin"}
    check(t,root,&cfg,1,0,0)
    cfg.exclusions.paths=nil
    testing.expect(t,os.remove(e.join_path(root,"hidden.odin"))==nil)
    check(t,root,&cfg,0,0,1)
}

@test
state_saved_metadata_is_checked_before_replacement :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"invalid-saved")
    file:=e.state_expectations_path(root)
    item:=e.State_Expectation{"main.odin","probe","read","p",1}
    for invalid in ([]string{"{","null","{}",`[{"file":"../escape.odin","parameter":"a","input":1,"procedure":"f","package_name":"p"}]`,
         `[{"file":"a.odin","parameter":"a","input":1,"procedure":"f","package_name":"p","extra":42}]`}) {
        testing.expect_value(t,e.write_metadata_file(file,transmute([]u8)invalid),"")
        testing.expect(t,e.save_state_expectation(root,{},item,true)!="")
        bytes,_:=os.read_entire_file(file,context.allocator)
        testing.expect_value(t,string(bytes),invalid)
    }
    for name in ([]string{"/tmp/test.odin","../test.odin","sub/../test.odin","a\\b.odin","C:/test.odin","./main.odin","bad.txt"}) {
        item.file=name
        testing.expect(t,!e.state_valid_expectation(item))
    }
}
