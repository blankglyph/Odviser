#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
memory_imported_production_in_test_directories :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"memory-production-layout")
    cache:=e.index_cache_path(root)
    leak :: "strand :: proc() { q:=new(int); _=q^ }\n"
    Source :: struct { code:string, leaks,test_only:bool, active_target,production_target:string }
    sources:=map[string]Source{
        "app.odin"={code="package app\nimport a \"model\"\nimport b \"fixtures\"\nrun :: proc() { a.strand(); b.strand() }\n"},
        "model/store.odin"={code="package model\nimport nested \"../fixtures\"\n"+leak+"next :: proc() { nested.next() }\n", leaks=true},
        "fixtures/store.odin"={code="package fixtures\nimport nested \"../tests\"\n"+leak+"next :: proc() { nested.strand() }\n", leaks=true},
        "tests/store.odin"={code="package checks\nimport nested \"../test\"\n"+leak+"next :: proc() { nested.strand() }\n", leaks=true},
        "test/store.odin"={code="package cases\n"+leak, leaks=true},
        "fixtures/extra_test.odin"={code="package fixtures\nimport extra \"../test/support\"\nonly_in_tests :: proc() { p:=new(int); _=p^; extra.strand() }\n", leaks=true, test_only=true},
        "fixtures/extra_test_windows.odin"={code="package fixtures\nwindows_test_only :: proc() { p:=new(int); _=p^ }\n", leaks=true, test_only=true, active_target="windows_amd64"},
        "fixtures/verification.odin"={code="// Compile this package check only for odin test.\n#+test\npackage fixtures\nimport extra \"../test/support\"\nverify :: proc() { p:=new(int); _=p^; extra.strand() }\n", leaks=true, test_only=true},
        "test/support/store.odin"={code="package support\n"+leak, leaks=true, test_only=true},
        "platform.odin"={code="#+build linux\npackage app\nimport platform \"tests/linux_support\"\nrun_linux :: proc() { platform.strand() }\n", active_target="linux_amd64"},
        "tests/linux_support/store.odin"={code="package linux_support\n"+leak, leaks=true, production_target="linux_amd64"},
    }
    for file,src in sources {
        path:=e.join_path(root,file)
        dir:=filepath.dir(path)
        err:=os.make_directory_all(dir)
        testing.expectf(t,err==nil || err==.Exist && os.is_directory(dir),"Create %s: %v",dir,err)
        testing.expect(t,os.write_entire_file(path,transmute([]u8)src.code)==nil)
    }
    for target in ([2]string{"windows_amd64","linux_amd64"}) { for exclude in ([2]bool{false,true}) {
        config:=e.Config{target=target,exclusions={tests=exclude}}
        cold:=e.build_catalog(root,&config,cache_path=cache)
        warm:e.Catalog; syntax:e.Catalog_Syntax
        e.build_catalog_into(&warm,root,&config,nil,cache,&syntax)
        testing.expect(t,len(syntax.files)==len(cold.sources) && !syntax.stale)
        e.apply_catalog_syntax(&warm,&syntax)
        if !expect_same_catalog(t,&warm,&cold,"production package layout") { return }
        for c in ([2]^e.Catalog{&cold,&warm}) {
            inventory:map[string]int
            for source in c.sources {
                path,_:=e.relative_path(c.root,source.path); inventory[path]+=1
                testing.expectf(t,path in sources,"Unexpected source %s",path)
            }
            testing.expect_value(t,c.file_count,len(c.sources))
            for file,source in sources {
                test_only:=source.test_only || source.production_target!="" && source.production_target!=target
                testing.expectf(t,inventory[file]==(0 if exclude && test_only else 1),"Source %s occurs %d times (%s, exclude %v)",file,inventory[file],target,exclude)
            }
            testing.expect_value(t,e.count_changed_sources(root,&config,c.sources[:],imported_directories=c.imported_directories[:]),0)
            for include in ([2]bool{false,true}) {
                idx:=e.build_cleanup_index(c,include); overview:=e.memory_overview(&idx,c)
                path:=e.memory_cache_path(root,include); key:=e.memory_cache_key(c,include)
                if c==&cold {
                    testing.expect(t,e.save_memory_cache(path,key,&idx,&overview))
                } else {
                    restored:e.Cleanup_Index; snapshot:e.Memory_Overview
                    if !testing.expect(t,e.load_memory_cache(path,key,&restored,&snapshot)) { return }
                    testing.expect_value(t,len(restored.allocations),len(idx.allocations))
                    if !testing.expect_value(t,len(snapshot.warnings),len(overview.warnings)) { return }
                    for w,i in snapshot.warnings {
                        testing.expect_value(t,w.kind,overview.warnings[i].kind)
                        testing.expect_value(t,w.site.source,overview.warnings[i].site.source)
                    }
                }
                warnings:map[string]int
                for w in overview.warnings {
                    testing.expect_value(t,w.kind,e.Memory_Warning_Kind.Unreleased)
                    path,_:=e.relative_path(c.root,w.site.source.file); warnings[path]+=1
                    testing.expectf(t,path in sources,"Unexpected warning in %s",path)
                }
                tests_visible:=include && !exclude
                for file,source in sources {
                    active:=source.active_target=="" || source.active_target==target
                    test_only:=source.test_only || source.production_target!="" && source.production_target!=target
                    visible:=source.leaks && active && (tests_visible || !test_only)
                    testing.expectf(t,warnings[file]==(1 if visible else 0),"%s: %d warnings, target %s, include %v, exclude %v",file,warnings[file],target,include,exclude)
                }
                testing.expect_value(t,len(overview.warnings),len(idx.allocations))
            }
        }
    } }
}

@test
memory_baseline_controls :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    catalog := e.build_catalog(e.absolute_path("tests/fixtures/memory_baseline"), &e.Config{odin_root=ODIN_ROOT})
    for include_tests in ([2]bool{false, true}) {
        idx := e.build_cleanup_index(&catalog, include_tests)
        overview := e.memory_overview(&idx, &catalog)
        testing.expect(t, !overview.limited)
        test_site, wrapped, conditional := false, false, false
        for alloc in idx.allocations {
            if catalog.entries[alloc.site.entry].name == "test_file_allocation" { test_site=true }
        }
        for warning in overview.warnings {
            name := catalog.entries[warning.site.entry].name
            if name=="double_release" && warning.kind==.Double_Free { wrapped=true; testing.expect(t,!warning.possible) }
            if name=="runtime_choice" && warning.kind==.Use_After_Free { conditional=true; testing.expect(t,warning.possible) }
            if name=="balanced" || name=="balanced_iterations" {
                testing.expectf(t,warning.kind!=.Use_After_Free && warning.kind!=.Double_Free && warning.kind!=.Unreleased,
                                "%s: unexpected %v",name,warning.kind)
            }
        }
        testing.expect_value(t, test_site, include_tests)
        testing.expect(t, wrapped && conditional)
    }
}
