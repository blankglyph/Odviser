package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

state_fixture_entry :: proc(c:^e.Catalog, pkg,name:string) -> ^e.Catalog_Entry {
    for &entry in c.entries {
        if entry.package_name==pkg && entry.name==name && entry.kind!=.Package { return &entry }
    }
    return nil
}

// Expected occurrences were read from the fixture, independently of the walker.
// Several targets on one line must remain distinct, including repeated reads.
state_verify_fixture :: proc(t:^testing.T,c:^e.Catalog) {
    index:=e.build_state_index(c)
    testing.expect(t,!index.incomplete)
    for gap in index.gaps { testing.expectf(t,false,"%s:%d %s",gap.source.file,gap.source.line,gap.reason) }
    model:=state_fixture_entry(c,"model","Content")
    local:=state_fixture_entry(c,"state_access","Content")
    if !testing.expect(t,model!=nil && local!=nil) { return }
    Expected :: struct { line:int, kind:e.State_Access_Kind, path,body:string }
    expected:=[]Expected{
        {12,.Initialize,"initial.mode","initial"},
        {15,.Write,"a.workspace.content.mode","edit"},
        {16,.Read_Write,"b.workspace.content.mode","edit"},
        {16,.Read,"a.workspace.content.mode","edit"},
        {17,.Write,"a.workspace.content.mode","edit"},
        {17,.Write,"b.workspace.content.mode","edit"},
        {17,.Read,"b.workspace.content.mode","edit"},
        {17,.Read,"a.workspace.content.mode","edit"},
        {18,.Address,"a.workspace.content.mode","edit"},
        {19,.Read,"a.workspace.content.mode","edit"},
        {19,.Read,"a.workspace.content.mode","edit"},
        {20,.Write,"b.workspace.content.mode","edit"},
        {35,.Write,"dup.workspace.content.mode","copy_and_reset"},
        {37,.Write,"a.other.mode","copy_and_reset"},
        {40,.Write,"e.workspace.content.mode","copy_and_reset.f"},
        {45,.Address,"e.workspace.content.mode","forward"},
        {48,.Write,"item.mode","loop"},
        {49,.Write,"data[].mode","loop"},
        {54,.Write,"tab.mode","fresh"},
    }
    ids:=e.state_accesses(&index,{model,"mode"})
    for owner in ([2]^e.Catalog_Entry{state_fixture_entry(c,"model","Alias"),state_fixture_entry(c,"state_access","Editor")}) {
        target,found:=e.state_field_target(&index,owner,"mode")
        testing.expect(t,found && target==e.State_Target{model,"mode"})
    }
    _,wrong:=e.state_field_target(&index,model,"unknown")
    testing.expect(t,!wrong)
    testing.expect_value(t,len(ids),len(expected))
    previous:=-1
    for id,i in ids {
        s:=index.sites[id]
        x:=s.source
        hit,found:=e.state_target_at(&index,x.file,x.offset)
        testing.expect(t,found && hit==s.target)
        testing.expect(t,x.offset>previous && s.entry.file.src[x.offset:x.end_offset]=="mode")
        previous=x.offset
        if i>=len(expected) { continue }
        want:=expected[i]
        testing.expectf(t,x.line==want.line && s.kind==want.kind && s.path==want.path && s.entry.name==want.body,
            "mode occurrence %d expected %v, got %d %v %s in %s",i,want,x.line,s.kind,s.path,s.entry.name)
        testing.expect_value(t,s.deferred,x.line==20)
        if x.line==15 { testing.expect(t,s.conditional && s.root==.Parameter) }
        if x.line==35 { testing.expect(t,s.root==.Local) }
    }
    testing.expect_value(t,len(e.state_accesses(&index,{local,"mode"})),2)
    testing.expect_value(t,len(e.state_accesses(&index,{model,"preferred"})),1)
    parents:=e.state_parent_writes(&index,model)
    if testing.expect_value(t,len(parents),2) {
        testing.expect_value(t,index.sites[parents[0]].source.line,22)
        testing.expect_value(t,index.sites[parents[1]].source.line,36)
    }
    // A pointer assignment never replaces the pointee. A bare pointee write
    // has no field identity until a later interprocedural query binds it.
    put:=state_fixture_entry(c,"state_access","put")
    stores:=index.by_entry[put]
    if testing.expect_value(t,len(stores),1) {
        s:=index.sites[stores[0]]
        testing.expect(t,s.path=="p^" && s.kind==.Write && s.target.owner==nil && s.root==.Parameter)
    }
    g:=state_fixture_entry(c,"state_access","total")
    global_sites:=e.state_accesses(&index,{g,""})
    if testing.expect_value(t,len(global_sites),5) {
        lines:=[5]int{11,12,24,25,27}
        kinds:=[5]e.State_Access_Kind{.Initialize,.Read,.Read_Write,.Read,.Read}
        for id,i in global_sites {
            s:=index.sites[id]
            testing.expect_value(t,s.source.line,lines[i])
            testing.expect_value(t,s.kind,kinds[i])
            testing.expect_value(t,s.entry.file.src[s.source.offset:s.source.end_offset],"total")
        }
    }
    imported:=state_fixture_entry(c,"model","total")
    for id in e.state_accesses(&index,{imported,""}) {
        s:=index.sites[id]
        testing.expect(t,s.kind==.Initialize || s.kind==.Write && s.source.line==25)
    }
    testing.expect_value(t,len(e.state_accesses(&index,{imported,""})),2)
    leaf:=state_fixture_entry(c,"state_access","Leaf")
    exposed:=e.state_accesses(&index,{leaf,"n"})
    if testing.expect_value(t,len(exposed),6) {
        lines:=[6]int{17,22,28,29,34,39}
        paths:=[6]string{"x.n","x.n","v.n","v.n","x.n","local.n"}
        for id,i in exposed {
            site:=index.sites[id]
            testing.expect_value(t,site.source.line,lines[i])
            testing.expect_value(t,site.path,paths[i])
            if i==4 { testing.expect_value(t,site.source.column,34) }
        }
    }
    // No global n is touched by implicit member access, local shadows or
    // the type-only arguments to size_of and type_of.
    testing.expect_value(t,len(e.state_accesses(&index,{state_fixture_entry(c,"state_access","n"),""})),1)
    containers:=e.state_parent_writes(&index,leaf)
    if testing.expect_value(t,len(containers),1) { testing.expect_value(t,index.sites[containers[0]].source.line,11) }
    // A multi-result local initializer evaluates the shared RHS once.
    seed:=state_fixture_entry(c,"state_access","seed")
    testing.expect_value(t,len(e.state_accesses(&index,{seed,""})),2)
    for name,i in ([2]string{"Left","Right"}) {
        owner:=state_fixture_entry(c,"state_access",name)
        uses:=e.state_accesses(&index,{owner,"flag"})
        if testing.expect_value(t,len(uses),2) {
            testing.expect(t,index.sites[uses[0]].kind==.Initialize)
            testing.expect(t,index.sites[uses[1]].kind==(.Write if i==0 else .Read))
        }
    }
}

@test
state_direct_sites_on_cold_and_cached_catalogs :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    cache:=e.index_cache_path(test_root(t,"state-access"))
    for pass in 0..<2 {
        c:=e.build_catalog(e.absolute_path("tests/fixtures/state_access"),&e.Config{target="windows_amd64"},cache_path=cache)
        testing.expect_value(t,len(c.diagnostics),0)
        state_verify_fixture(t,&c)
        if pass==0 {
            with_tests:=e.build_state_index(&c,{include_tests=true})
            model:=state_fixture_entry(&c,"model","Content")
            testing.expect_value(t,len(e.state_accesses(&with_tests,{model,"mode"})),20)
            c.syntax_pending=true
            pending:=e.build_state_index(&c)
            testing.expect(t,pending.incomplete && len(pending.sites)==0 && c.syntax_pending)
            c.syntax_pending=false
            stop:=true
            cancelled:=e.build_state_index(&c,{stop=&stop})
            testing.expect(t,cancelled.cancelled && cancelled.incomplete && len(cancelled.sites)==0)
        }
    }
}

@test
state_target_variants_and_early_return :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for target in ([]string{"windows_amd64","linux_amd64"}) {
        c:=e.build_catalog(e.absolute_path("tests/fixtures/state_access"),&e.Config{target=target})
        idx:=e.build_state_index(&c)
        p:=state_fixture_entry(&c,"state_access","Platform")
        win:=target=="windows_amd64"
        ids:=e.state_accesses(&idx,{p,"windows"})
        testing.expect_value(t,len(ids),1+int(win))
        testing.expect_value(t,len(e.state_accesses(&idx,{p,"other"})),int(!win))
        for id in ids {
            site:=idx.sites[id]
            if site.entry.name=="calibrate" { testing.expect(t,site.conditional) }
        }
        model:=state_fixture_entry(&c,"model","Content")
        testing.expect_value(t,len(e.state_accesses(&idx,{model,"mode"})),19+int(!win))
    }
}

@test
state_context_requires_runtime_identity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"state-context")
    root:=e.join_path(base,"project")
    sdk:=e.join_path(base,"sdk")
    runtime_path:=e.join_path(sdk,"base","runtime")
    _=os.make_directory_all(root); _=os.make_directory_all(runtime_path)
    _=os.write_entire_file(e.join_path(runtime_path,"runtime.odin"),"package runtime\nContext :: struct { user_index: int }\n")
    _=os.write_entire_file(e.join_path(root,"main.odin"),`package probe
import rt "base:runtime"
Context :: struct { user_index:int }
set :: proc(c:^rt.Context) { context.user_index = c.user_index }
`)
    c:=e.build_catalog(root,&e.Config{odin_root=sdk})
    idx:=e.build_state_index(&c)
    real:=state_fixture_entry(&c,"runtime","Context")
    fake:=state_fixture_entry(&c,"probe","Context")
    testing.expect(t,real!=nil && fake!=nil && !idx.incomplete)
    testing.expect_value(t,len(e.state_accesses(&idx,{fake,"user_index"})),0)
    ids:=e.state_accesses(&idx,{real,"user_index"})
    if testing.expect_value(t,len(ids),2) {
        testing.expect(t,idx.sites[ids[0]].root==.Context && idx.sites[ids[0]].kind==.Write)
        testing.expect(t,idx.sites[ids[1]].root==.Parameter && idx.sites[ids[1]].kind==.Read)
    }
}

@test
state_ambiguous_promotion_and_unknowns_do_not_guess :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"state-ambiguous")
    _=os.write_entire_file(e.join_path(root,"main.odin"),`package probe
A :: struct { mode:int }
B :: struct { mode:int }
Both :: struct { using a:A, using b:B }
bad :: proc(x:^Both, y:^Missing) {
    x.mode = 1
    y.mode = 2
    x.a.mode = 3
}
`)
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c)
    testing.expect(t,idx.incomplete && len(idx.gaps)>=2)
    for gap in idx.gaps { testing.expect(t,gap.source.line>0 && strings.trim_space(gap.reason)!="") }
    for &d in c.entries {
        if d.name=="A" { testing.expect_value(t,len(e.state_accesses(&idx,{&d,"mode"})),1) }
        if d.name=="B" { testing.expect_value(t,len(e.state_accesses(&idx,{&d,"mode"})),0) }
    }
}

// Bind the last identifier of each operation to its declaring type. Counting
// writes alone would miss swapped package identities and duplicate operands.
state_verify_inference :: proc(t:^testing.T,c:^e.Catalog,pick_left:bool) {
    idx:=e.build_state_index(c)
    row:=state_fixture_entry(c,"state_access","Row")
    imported:=state_fixture_entry(c,"model","Row")
    if !testing.expect(t,row!=nil && imported!=nil && !idx.incomplete) { return }
    Expected :: struct { line,column:int, body:string, kind:e.State_Access_Kind, root:e.State_Root }
    check :: proc(t:^testing.T,idx:^e.State_Index,owner:^e.Catalog_Entry,expected:[]Expected) {
        ids:=e.state_accesses(idx,{owner,"value"})
        if !testing.expect_value(t,len(ids),len(expected)) { return }
        for id,i in ids {
            site:=idx.sites[id]
            x:=site.source
            want:=expected[i]
            testing.expectf(t,site.entry.name==want.body && x.line==want.line && x.column==want.column &&
                site.kind==want.kind && site.root==want.root,"%s.Row.value expected %v, got %s:%d:%d %v %v",
                owner.package_name,want,site.entry.name,x.line,x.column,site.kind,site.root)
            testing.expect(t,site.entry.file.src[x.offset:x.end_offset]=="value")
            target,ok:=e.state_target_at(idx,x.file,x.offset)
            testing.expect(t,ok && target==e.State_Target{owner,"value"})
        }
    }
    check(t,&idx,imported,{
        {13,11,"convert",.Write,.Local},
        {14,20,"convert",.Read_Write,.Temporary},
        {73,36,"map_keys",.Write,.Local},
        {79,13,"multi_pointer",.Write,.Local},
    })
    check(t,&idx,row,{
        {19,37,"slice_rows",.Write,.Local},
        {21,13,"slice_rows",.Read_Write,.Local},
        {22,21,"slice_rows",.Write,.Parameter},
        {23,31,"slice_rows",.Read,.Local},
        {28,14,"make_rows",.Write,.Local},
        {30,31,"make_rows",.Write,.Local},
        {32,16,"make_rows",.Write,.Local},
        {33,34,"make_rows",.Read_Write,.Local},
        {41,12,"choose",.Write,.Local},
        {42,27,"choose",.Write,.Temporary},
        {44,14,"choose",.Write,.Local},
        {48,7,"destinations",.Write,.Parameter},
        {48,16,"destinations",.Write,.Parameter},
        {48,26,"destinations",.Read,.Parameter},
        {48,35,"destinations",.Read,.Parameter},
        {50,10,"destinations",.Write,.Local},
        {59,34,"choose_global",.Write,.Temporary},
        {61,14,"choose_global",.Write,.Local},
        {67,14,"make_pair",.Write,.Local},
        {73,48,"map_keys",.Read,.Local},
    })
    // An array slice is a view. Only the whole Table reset replaces its
    // inline rows. Assigning a new pointer to Table.link replaces no Row.
    parents:=e.state_parent_writes(&idx,row)
    if testing.expect_value(t,len(parents),1) {
        s:=idx.sites[parents[0]]
        testing.expect(t,s.entry.name=="destinations" && s.source.line==52 && s.path=="t^")
    }
    table:=state_fixture_entry(c,"state_access","Table")
    testing.expect_value(t,len(e.state_accesses(&idx,{table,"rows"})),3)
    // Inference must not evaluate bounds, lengths, casts or branches twice.
    for v in ([]struct { name:string, lines:[]int }{
        {"lo",{19,20,22,28,32,44,67}}, {"hi",{19,20,22,27,29,65}},
        {"enabled",{40,42,43,59}}, {"data",{12,14,15}},
    }) {
        g:=state_fixture_entry(c,"state_access",v.name)
        ids:=e.state_accesses(&idx,{g,""})
        if !testing.expect_value(t,len(ids),1+len(v.lines)) { continue }
        for id,i in ids[1:] {
            s:=idx.sites[id]
            testing.expect(t,s.kind==.Read && s.source.line==v.lines[i])
        }
    }
    for name in ([]string{"left","right"}) {
        g:=state_fixture_entry(c,"state_access",name)
        ids:=e.state_accesses(&idx,{g,""})
        selected:=pick_left==(name=="left")
        if !testing.expect_value(t,len(ids),2+int(selected)) { continue }
        testing.expect(t,idx.sites[ids[1]].source.line==59 && idx.sites[ids[1]].conditional)
        if selected { testing.expect(t,idx.sites[ids[2]].source.line==60 && !idx.sites[ids[2]].conditional) }
    }
}

@test
state_inference_preserves_targets_and_operand_counts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    cache:=e.index_cache_path(test_root(t,"state-inference"))
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        cfg:=e.Config{target=target}
        pick_left:=target=="windows_amd64"
        if pick_left { append(&cfg.defines,"PICK_LEFT=true") }
        for pass in 0..<2 {
            c:=e.build_catalog(e.absolute_path("tests/fixtures/state_access"),&cfg,cache_path=cache)
            testing.expect_value(t,len(c.diagnostics),0)
            state_verify_inference(t,&c,pick_left)
        }
    }
}

@test
state_inference_rejects_shadowed_make_and_incompatible_choices :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"state-unknown")
    _=os.write_entire_file(e.join_path(root,"main.odin"),`package probe
A :: struct { value:int }
B :: struct { value:int }
shadow :: proc() {
    make :: proc($T:typeid) -> []B { return nil }
    rows := make([]A)
    rows[0].value = 1
}
// Deliberately ill-typed editor input. Neither arm can be chosen safely.
bad :: proc(a:^A,b:^B,flag:bool) {
    x := a if flag else b
    x.value = 2
    y := a if flag else unknown()
    y.value = 3
    a.value = 4
}
`)
    c:=e.build_catalog(root,&e.Config{})
    idx:=e.build_state_index(&c)
    testing.expect(t,idx.incomplete && len(idx.gaps)>=3)
    a:=state_fixture_entry(&c,"probe","A")
    b:=state_fixture_entry(&c,"probe","B")
    ids:=e.state_accesses(&idx,{a,"value"})
    if testing.expect_value(t,len(ids),1) { testing.expect_value(t,idx.sites[ids[0]].source.line,15) }
    testing.expect_value(t,len(e.state_accesses(&idx,{b,"value"})),0)
}
