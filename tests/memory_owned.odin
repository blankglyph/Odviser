#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_type_aliases_preserve_allocator_and_ownership_evidence :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_type_identity"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&idx,&catalog)
    lookup:=e.memory_evidence_index(&idx,&overview)
    diagnostics:map[string]bool
    for warning in overview.warnings {
        if warning.kind==.Context_Result { diagnostics[catalog.entries[warning.site.entry].name]=true }
    }
    for name in ([]string{"unrelated","nominal","pointer"}) { testing.expectf(t,diagnostics[name],"Missing context result for %s",name) }
    for name in ([]string{"direct","through_alias"}) { testing.expect(t,!diagnostics[name]) }
    for p in overview.procedures {
        switch catalog.entries[p.entry].name {
        case "direct","through_alias","compare": testing.expect(t,p.takes_allocator)
        case "unrelated","nominal","pointer": testing.expect(t,!p.takes_allocator)
        }
    }
    expected_owned:=map[string]struct{field,flag,destructor:string}{
        "standard"={"data","owned","clear_kit"}, "aliased"={"payload","dispose","clear_parcel"},
        "renamed"={"page","ready","clear_renamed"}, "wrapped"={"message","complete","clear_letter"},
    }
    seen:map[string]bool
    library_sites:=0
    for allocation,i in idx.allocations {
        name:=catalog.entries[allocation.site.entry].name
        fact:=overview.allocations[i]
        if name=="direct" || name=="through_alias" {
            seen[name]=true
            testing.expect_value(t,fact.allocators,bit_set[e.Memory_Allocator_Kind]{.Caller})
            testing.expect_value(t,len(fact.outcomes),1)
            for outcome in fact.outcomes {
                if !testing.expect(t,outcome.allocator>=0) { continue }
                g:=overview.allocators[outcome.allocator]
                testing.expect(t,g.has_site && g.kind==.Caller && g.site.label=="pool")
                testing.expect_value(t,catalog.entries[g.site.entry].name,"compare")
                testing.expect_value(t,idx.allocator_parameters[g.identity].site.source,g.site.source)
                path:=e.memory_evidence(&lookup,{.Outcome,i,0})
                allocator_site,allocated:=false,false
                for step in path.steps {
                    if step.kind==.Allocator && step.site.source==g.site.source { allocator_site=true }
                    if step.kind==.Allocation && step.site.source==allocation.site.source { allocated=true }
                }
                testing.expectf(t,allocator_site && allocated,"Missing source evidence for %s",name)
            }
        } else if name=="from_library" {
            library_sites+=1
            testing.expect_value(t,fact.allocators,bit_set[e.Memory_Allocator_Kind]{.Caller})
            testing.expect(t,!allocation.owns_allocator)
        } else if expected,ok:=expected_owned[name]; ok {
            seen[name]=true
            testing.expect_value(t,fact.fate,e.Memory_Fate.Released)
            path:=e.memory_evidence(&lookup,{.Outcome,i,0})
            if !testing.expect(t,path.ownership>0 && path.stop==.Complete) { continue }
            row:=idx.ownership[path.ownership-1]
            testing.expect_value(t,row.state,e.Memory_Ownership_State.Owned)
            testing.expect_value(t,row.field,expected.field)
            testing.expect_value(t,row.flag,expected.flag)
            testing.expect_value(t,row.site.text,fmt.tprintf("%s(&v)",expected.destructor))
            if !testing.expect(t,row.release>=0) { continue }
            witness:=e.memory_evidence(&lookup,{.Ownership,path.ownership-1,0})
            if !testing.expect(t,len(witness.steps)>0) { continue }
            last:=witness.steps[len(witness.steps)-1]
            testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Release)
            testing.expect_value(t,last.site.source,idx.releases[row.release].site.source)
            testing.expect_value(t,catalog.entries[last.site.entry].name,expected.destructor)
            testing.expect_value(t,last.site.text,fmt.tprintf("delete(v.%s)",expected.field))
        } else if name=="unchanged" {
            seen[name]=true
            testing.expect_value(t,fact.fate,e.Memory_Fate.Unreleased)
            path:=e.memory_evidence(&lookup,{.Outcome,i,0})
            for step in path.steps { testing.expect(t,step.kind!=.Release) }
        }
    }
    testing.expect_value(t,len(seen),7)
    testing.expect_value(t,library_sites,2)
}

@test
memory_ownership_pairs_follow_the_record_version :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_owned"),&e.Config{odin_root=ODIN_ROOT})
    index:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&index,&catalog)
    lookup:=e.memory_evidence_index(&index,&overview)
    expected:=map[string]e.Memory_Fate{
        "owned"=.Released, "borrowed heap"=.Released, "copy"=.Released,
        "old"=.Unreleased, "new"=.Released, "runtime"=.Possibly_Released,
        "owned arm"=.Released, "caller loan"=.Released, "wrapper"=.Mixed,
        "maybe owned"=.Possibly_Released, "loan only"=.Unreleased,
        "inverse owned"=.Released, "inverse borrowed"=.Unreleased,
        "address old"=.Unreleased, "address new"=.Released, "address flag"=.Released,
        "opaque flag"=.Possibly_Released, "disabled"=.Unreleased,
        "optional call"=.Possibly_Released, "old on false"=.Possibly_Released, "new on true"=.Released,
    }
    fates:map[string]e.Memory_Fate
    for a,i in index.allocations {
        if a.site.text=="new(int)" { testing.expect_value(t,overview.allocations[i].fate,e.Memory_Fate.Released); continue }
        fates[a.site.text]=overview.allocations[i].fate
        if a.site.text==`strings.clone("owned")` {
            path:=e.memory_evidence(&lookup,{.Outcome,i,0})
            testing.expectf(t,path.ownership>0 && path.stop==.Complete,"Missing ownership on allocation trace: %v",path.stop)
        }
    }
    testing.expect_value(t,len(fates),len(expected))
    for name,want in expected {
        got,ok:=fates[fmt.aprintf(`strings.clone("%s")`,name)]
        testing.expectf(t,ok && got==want,"%s got %v, expected %v",name,got,want)
    }
    states:map[string]bit_set[e.Memory_Ownership_State]
    for row,i in index.ownership {
        proc_name:=catalog.entries[row.site.entry].name
        states[proc_name]+= {row.state}
        path:=e.memory_evidence(&lookup,{.Ownership,i,0})
        testing.expect(t,path.stop==.Complete && path.call==row.call && path.ownership==i+1)
        if len(path.steps)==0 { testing.expect(t,false); continue }
        last:=path.steps[len(path.steps)-1]
        if proc_name=="selected_return" {
            testing.expect_value(t,row.state,e.Memory_Ownership_State.Owned if row.site.text=="return (r)" else .Borrowed)
        }
        if row.release<0 { testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Return); continue }
        if row.state==.Borrowed || row.release_disabled {
            for step in path.steps { testing.expect(t,step.kind!=.Release) }
        } else {
            testing.expect_value(t,last.kind,e.Memory_Evidence_Kind.Release)
            testing.expect_value(t,last.site.source,index.releases[row.release].site.source)
        }
        if proc_name=="borrowed" {
            testing.expect(t,!path.possible)
            tiny:=e.memory_evidence(&lookup,{.Ownership,i,0},1)
            testing.expect(t,tiny.stop==.Search_Limit && len(tiny.steps)==1)
        }
        if proc_name=="disabled" { testing.expect(t,row.release_disabled) }
        if proc_name=="conditional" || proc_name=="opaque" { testing.expect(t,path.possible) }
        if proc_name=="wrapper" {
            testing.expect_value(t,path.steps[0].site.text,"wrapper(true)" if row.state==.Owned else "wrapper(false)")
        }
    }
    for expected_proc in ([]string{"copy_flag","choose","branch_result","wrapper","inverse","conditional_change","selected_return"}) {
        testing.expectf(t,states[expected_proc]=={.Owned,.Borrowed},"Unexpected ownership in %s: %v",expected_proc,states[expected_proc])
    }
    testing.expect(t,states["owned"]=={.Owned} && states["borrowed"]=={.Borrowed} && states["conditional"]=={.Conditional})
    testing.expect(t,states["through_flag"]=={.Owned} && states["opaque"]=={.Conditional} && states["disabled"]=={.Owned})
    testing.expect(t,states["unrelated_test"]=={})
    hazards:=0
    for w in overview.warnings {
        testing.expect(t,w.kind!=.Double_Free)
        if w.kind==.Use_After_Free {
            hazards+=1
            testing.expect_value(t,catalog.entries[w.site.entry].name,"owned_read")
            testing.expect(t,!w.possible)
        }
    }
    testing.expect_value(t,hazards,1)
}
