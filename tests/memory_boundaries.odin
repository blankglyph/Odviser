#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

@(test)
dependency_flow_across_project_roots_and_caches :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    tree:=e.absolute_path("tests/fixtures/memory_dependency_flow")
    for narrow in ([2]bool{false,true}) {
        root:=e.join_path(tree,"project") if narrow else tree
        output:=test_root(t,"dependency-flow"); cache:=e.index_cache_path(output)
        config:=e.Config{}
        cold:=e.build_catalog(root,&config,cache_path=cache)
        warm:e.Catalog; syntax:e.Catalog_Syntax
        e.build_catalog_into(&warm,root,&config,nil,cache,&syntax)
        testing.expect(t,len(cold.sources)==2 && len(syntax.files)==2 && !syntax.stale)
        e.apply_catalog_syntax(&warm,&syntax)
        if !expect_same_catalog(t,&warm,&cold,"dependency control flow") { return }
        for c in ([2]^e.Catalog{&cold,&warm}) {
            idx:=e.build_cleanup_index(c); overview:=e.memory_overview(&idx,c)
            expect_dependency_flow(t,c,&idx,&overview,narrow)
            path:=e.memory_cache_path(output,false); key:=e.memory_cache_key(c,false)
            if c==&cold { testing.expect(t,e.save_memory_cache(path,key,&idx,&overview)) }
            else {
                restored:e.Cleanup_Index; snapshot:e.Memory_Overview
                if !testing.expect(t,e.load_memory_cache(path,key,&restored,&snapshot)) { return }
                expect_dependency_flow(t,c,&restored,&snapshot,narrow)
            }
        }
    }
}

expect_dependency_flow :: proc(t:^testing.T,c:^e.Catalog,idx:^e.Cleanup_Index,o:^e.Memory_Overview,narrow:bool) {
    lookup:=e.memory_evidence_index(idx,o)
    testing.expect(t,!o.limited)
    saw_grain:=false
    for p in o.procedures { if c.entries[p.entry].package_name=="grain" { saw_grain=true } }
    testing.expect_value(t,saw_grain,!narrow)
    want:=map[string]e.Memory_Fate{
        "run grain.acquire(flag)" if narrow else "acquire new(int)"=.Released,
        "mixed grain.choose(original, flag)" if narrow else "choose new(int)"=.Released,
        "read_window grain.window(bytes, flag)" if narrow else "window make([]byte, 2)"=.Unreleased,
        "mixed new(int)"=.Possibly_Released, "forwarded new(int)"=.Released, "conditional new(int)"=.Possibly_Released,
    }
    for a,i in idx.allocations {
        name:=c.entries[a.site.entry].name
        key:=fmt.tprintf("%s %s",name,a.site.text); fate,ok:=want[key]
        testing.expectf(t,ok && o.allocations[i].fate==fate,"%s: expected %v, got %v",key,fate,o.allocations[i].fate)
        delete_key(&want,key)
        if name=="acquire" || name=="run" {
            path:=e.memory_evidence(&lookup,{.Outcome,i,0})
            testing.expect_value(t,path.stop,.Complete)
            acquired,released:=false,false
            for step in path.steps {
                proc_name:=c.entries[step.site.entry].name
                if step.kind==.Allocation && proc_name=="acquire" && step.site.text=="new(int)" { acquired=true }
                if step.kind==.Release && proc_name=="run" && step.site.text=="free(slab)" { released=acquired }
            }
            testing.expectf(t,released,"Missing acquisition or caller release in evidence: %v",path.steps)
        }
    }
    testing.expect_value(t,len(want),0)
    aliases,allocates:=e.GUARD_FALSE,e.GUARD_FALSE
    borrows,creates_window:=e.GUARD_FALSE,e.GUARD_FALSE
    unknown,release,maybe:=0,0,0
    for row in idx.boundaries {
        testing.expect(t,row.source.line>0)
        if row.kind==.Unknown {
            testing.expect_value(t,row.api,"../grain.opaque" if narrow else "opaque_source")
            unknown+=1
        }
        if row.api=="../grain.choose" {
            if row.kind==.Alias { aliases=row.guard }
            if row.kind==.Allocation { allocates=row.guard }
        }
        if row.api=="../grain.window" {
            if row.kind==.Borrow { borrows=row.guard }
            if row.kind==.Allocation { creates_window=row.guard }
        }
        if row.api=="../grain.dispose" && row.kind==.Release && row.guard==e.GUARD_TRUE { release+=1 }
        if row.api=="../grain.maybe_dispose" && row.kind==.Release && row.guard!=e.GUARD_TRUE && row.guard!=e.GUARD_FALSE { maybe+=1 }
    }
    testing.expect_value(t,unknown,1)
    if narrow {
        testing.expect(t,release==1 && maybe==1)
        for pair in ([2][2]e.Cleanup_Predicate{{aliases,allocates},{borrows,creates_window}}) {
            testing.expect(t,pair[0]!=e.GUARD_FALSE && pair[1]!=e.GUARD_FALSE)
            testing.expect_value(t,e.cleanup_and(&idx.conditions,pair[0],pair[1]),e.GUARD_FALSE)
            testing.expect_value(t,e.cleanup_or(&idx.conditions,pair[0],pair[1]),e.GUARD_TRUE)
        }
    }
}

@test
foreign_contracts_follow_linked_symbols_and_abi_after_cache_restore :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/foreign_contracts")
    cache:=e.index_cache_path(test_root(t,"foreign-abi"))
    config:=e.Config{odin_root=ODIN_ROOT}
    cold:=e.build_catalog(root,&config,cache_path=cache)
    warm:e.Catalog; syntax:e.Catalog_Syntax
    e.build_catalog_into(&warm,root,&config,nil,cache,&syntax)
    restored:map[string]bool
    for item in syntax.files { restored[item.parsed.pkg_name]=true }
    testing.expect(t,restored["bindings"] && restored["incompatible"] && !syntax.stale)
    e.apply_catalog_syntax(&warm,&syntax)
    if !expect_same_catalog(t,&warm,&cold,"foreign declarations") { return }
    for c in ([2]^e.Catalog{&cold,&warm}) {
        idx:=e.build_cleanup_index(c); overview:=e.memory_overview(&idx,c)
        lookup:=e.memory_evidence_index(&idx,&overview)
        releases:=map[string]string{
            "original"="sqlite3_finalize(stmt)", "explicit"="close_query(stmt)", "prefixed"="finalize(stmt)",
            "aliased"="finish(item=stmt)", "packaged"="s.free(p)", "local"="put_bytes(address=p)",
        }
        allocations:map[string]int
        for a,i in idx.allocations {
            name:=c.entries[a.site.entry].name
            allocations[name]+=1
            sdl:=name=="packaged" || name=="local" || name=="project"
            testing.expect_value(t,idx.boundary_domains[a.arena],"SDL memory" if sdl else "SQLite statements")
            testing.expect_value(t,a.site.label,"p" if sdl else "stmt")
            if call,ok:=releases[name]; ok {
                testing.expect_value(t,overview.allocations[i].fate,e.Memory_Fate.Released)
                path:=e.memory_evidence(&lookup,{.Outcome,i,0})
                found:=false
                for step in path.steps { if step.kind==.Release && step.site.entry==a.site.entry && step.site.text==call { found=true } }
                testing.expectf(t,found,"Missing matching release witness at %s",call)
            } else {
                testing.expect(t,name=="omitted" || name=="project")
                testing.expect_value(t,overview.allocations[i].fate,e.Memory_Fate.Unreleased)
            }
        }
        for name in releases { testing.expectf(t,allocations[name]==1,"Expected one acquisition in %s",name) }
        testing.expect(t,allocations["omitted"]==1 && allocations["project"]==1 && len(allocations)==8)
        unknown:map[string]int
        resolved:map[string]int
        for b in idx.boundaries {
            name:=c.entries[b.site.entry].name
            testing.expect(t,b.source.line>0)
            if name=="incompatible" || name=="unknown" {
                testing.expect_value(t,b.kind,e.Memory_Boundary_Kind.Unknown)
                unknown[name]+=1
            } else {
                testing.expect(t,b.kind==.Allocation || b.kind==.Release)
                sdl:=name=="packaged" || name=="local" || name=="project"
                if b.kind==.Allocation { testing.expect_value(t,b.api,"vendor:sdl3.malloc" if sdl else "sqlite3_prepare_v2") }
                if b.kind==.Release { testing.expect_value(t,b.api,"vendor:sdl3.free" if sdl else "sqlite3_finalize") }
                resolved[name]+=1
            }
        }
        for name in releases { testing.expectf(t,resolved[name]==2,"Missing boundary in %s",name) }
        testing.expect(t,resolved["omitted"]==1 && resolved["project"]==1)
        testing.expect(t,unknown["incompatible"]==5 && unknown["unknown"]==1)
    }
}

// Analyze these bodies as source. The invalid cleanup and stale accesses
// are never invoked by this test.
@test
memory_library_and_foreign_boundaries :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_boundaries/project"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    testing.expect(t,!o.limited)
    evidence:=e.memory_evidence_index(&idx,&o)
    sites:=map[string]e.Memory_Fate{
        "source_calls p"=.Released, "source_calls data"=.Released, "source_dangling data"=.Released,
        "unknown_effect value"=.Handed_Off, "partial surface"=.Released, "partial texture"=.Released,
        "partial_drop surface"=.Possibly_Released, "partial_drop texture"=.Released,
        "consume_stream stream"=.Released, "consume_stream surface"=.Released,
        "double_close stream"=.Released, "double_close surface"=.Released,
        "font_handoff font"=.Released, "font_bad_close font"=.Released, "font_retained font"=.Released,
        "resize old"=.Released, "resize_failure old"=.Released, "resize_fresh p"=.Released,
        "wrong_domain p"=.Unreleased, "query stmt"=.Released,
        "trim_read owned"=.Released, "opaque_view backing"=.Handed_Off, "opaque_operand supplied"=.Handed_Off, "opaque_operand independent"=.Released,
        "font_owned_input stream"=.Mixed, "font_owned_input font"=.Released,
    }
    for a,i in idx.allocations {
        name:=c.entries[a.site.entry].name
        key:=fmt.tprintf("%s %s",name,a.site.label)
        want,listed:=sites[key]
        testing.expectf(t,listed && o.allocations[i].fate==want,"%s: got %v, expected %v, listed %v",key,o.allocations[i].fate,want,listed)
        delete_key(&sites,key)
        if name=="unknown_effect" || name=="opaque_view" {
            path:=e.memory_evidence(&evidence,{.Outcome,i,0}); testing.expect_value(t,path.stop,.Opaque_Call)
        }
        if key=="font_owned_input stream" {
            outcomes:=o.allocations[i].outcomes; testing.expect_value(t,len(outcomes),2)
            for x,j in outcomes {
                path:=e.memory_evidence(&evidence,{.Outcome,i,j})
                testing.expect(t,x.boundary>0 && path.possible)
                success:=x.fate==.Transferred
                testing.expect_value(t,path.stop,.Complete if success else .Opaque_Call)
                if testing.expect(t,len(path.steps)>0) {
                    last:=path.steps[len(path.steps)-1]
                    testing.expect_value(t,last.kind,.Ownership_Transfer if success else .Opaque_Call)
                    testing.expect_value(t,last.site.guard,idx.boundaries[x.boundary-1].guard)
                }
            }
        }
        if name=="partial" || name=="partial_drop" || name=="query" {
            testing.expect(t,a.site.guard!=e.GUARD_TRUE && a.site.guard!=e.GUARD_FALSE)
            g:=o.allocators[o.allocations[i].outcomes[0].allocator]; testing.expect_value(t,g.kind,.External)
        }
    }
    testing.expectf(t,len(sites)==0,"Missing allocations %v",sites)
    warnings:=map[string]e.Memory_Warning_Kind{
        "double_close SDL.CloseIO(stream)"=.Double_Free, "source_dangling view[0]"=.Use_After_Free,
        "resize_failure alias^"=.Use_After_Free, "font_bad_close SDL.CloseIO(stream)"=.Boundary_Cleanup,
        "borrowed_bad_destroy SDL.DestroySurface(surface)"=.Boundary_Cleanup,
        "wrong_domain free(p)"=.Allocator_Mismatch, "wrong_domain SDL.malloc(16)"=.Unreleased,
    }
    for w,i in o.warnings {
        key:=fmt.tprintf("%s %s",c.entries[w.site.entry].name,w.site.text)
        kind,listed:=warnings[key]; testing.expectf(t,listed && kind==w.kind,"%s: got %v, listed %v",key,w.kind,listed)
        delete_key(&warnings,key)
        if w.kind==.Boundary_Cleanup {
            path:=e.memory_evidence(&evidence,{.Warning,i,0})
            testing.expect_value(t,path.stop,.Complete)
            if testing.expect(t,len(path.steps)>=2) {
                last:=path.steps[len(path.steps)-1]
                expected:=e.Memory_Evidence_Kind.Ownership_Transfer if c.entries[w.site.entry].name=="font_bad_close" else .Backing_Borrow
                found:=false
                for step in path.steps[:len(path.steps)-1] { if step.kind==expected && step.site.source==w.related.source { found=true } }
                testing.expectf(t,found,"No %v at the original boundary in %v",expected,path.steps)
                testing.expect_value(t,last.kind,.Release_Attempt); testing.expect_value(t,last.site.source,w.site.source)
            }
            testing.expect(t,!w.possible)
        }
    }
    testing.expectf(t,len(warnings)==0,"Missing warnings %v",warnings)
    evidence_rows:=map[string]e.Memory_Boundary_Kind{
        "../library.create"=.Allocation, "../library.initialize"=.Alias, "../library.finish"=.Release, "../library.tail"=.Borrow,
        "core:strings.trim_space"=.Borrow, "core:unicode/utf8.decode_rune_in_string"=.Observe,
        "opaque"=.Unknown, "sqlite3_prepare_v2"=.Allocation, "sqlite3_finalize"=.Release,
    }
    transfer,unspecified:=e.GUARD_FALSE,e.GUARD_FALSE
    for p in o.procedures { for i in p.boundaries {
        b:=idx.boundaries[i]
        testing.expect_value(t,b.site.entry,p.entry)
        if wanted,ok:=evidence_rows[b.api]; ok && c.entries[p.entry].name!="zero_query" {
            testing.expect_value(t,b.kind,wanted); testing.expect(t,b.source.line>0 && b.reference!="")
            if b.api=="../library.finish" { testing.expect_value(t,b.source.line,4); testing.expect(t,strings.contains(b.reference,"storage.odin:4")) }
            delete_key(&evidence_rows,b.api)
        }
        if c.entries[p.entry].name=="font_handoff" {
            if b.kind==.Transfer { transfer=b.guard }
            if b.kind==.Unknown { unspecified=b.guard }
        }
    } }
    testing.expectf(t,len(evidence_rows)==0,"Missing source or contract evidence %v",evidence_rows)
    testing.expect(t,transfer!=e.GUARD_FALSE && unspecified!=e.GUARD_FALSE)
    testing.expect_value(t,e.cleanup_and(&idx.conditions,transfer,unspecified),e.GUARD_FALSE)
    seen:bit_set[e.Memory_Borrow_State]
    for row in o.borrows {
        if c.entries[row.use.entry].name=="resize_failure" {
            seen+={row.state}; testing.expect_value(t,row.possible,row.state==.May_Move)
        }
    }
    testing.expect_value(t,seen,{.Observed,.May_Move})
}
