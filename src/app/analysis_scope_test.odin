package main

import "base:runtime"
import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:thread"
import e "../engine"

when ODIN_TEST {
    @test
    concurrent_scope_edits_normalize_existing_rules :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        hidden:=e.join_path(root,"hide.odin")
        testing.expect(t,os.write_entire_file(hidden,"package sample\nhidden :: proc() {}")==nil)
        external:=e.join_path(home,"project-other","external.odin")
        initial:=e.Analysis_Exclusions{paths=[]string{hidden,"nested/../archive",external,"../shared",""}}
        data,encode_err:=json.marshal(initial)
        if !testing.expect(t,encode_err==nil && e.write_metadata_file(analysis_scope_path(root),data)=="") { return }
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        await_reindexed_memory(t,a); await_reindexed_memory(t,b)
        Writer :: struct { editor:^Editor, gate:sync.Barrier, saved:bool }
        w:=Writer{editor=b}; sync.barrier_init(&w.gate,2)
        worker:=thread.create(proc(th:^thread.Thread) {
            w:=(^Writer)(th.data)
            sync.barrier_wait(&w.gate)
            w.saved=save_analysis_exclusion(w.editor,"",true)==""
        })
        worker.data=&w; thread.start(worker)
        sync.barrier_wait(&w.gate)
        err:=save_analysis_exclusion(a,"new folder",true)
        thread.join(worker); thread.destroy(worker)
        testing.expect(t,w.saved && err=="")
        disk,msg:=read_analysis_scope(root,{})
        if !testing.expect(t,msg=="" && disk.tests && len(disk.paths)==6) { return }
        for expected,i in ([]string{"./hide.odin","./archive",external,"../shared","","./new folder"}) {
            testing.expect_value(t,disk.paths[i],expected)
        }
        // Removing a normalized rule from a stale window must retain the other edits.
        set_analysis_exclusion(b,hidden,false); await_reindexed_memory(t,b)
        testing.expect(t,e.catalog_entry(b.catalog,e.cat(b.catalog.root,"::hidden"))!=nil)
        testing.expect(t,b.catalog.analysis_settings.exclusions.tests && !b.cleanup_review.cache_hit)
        testing.expect(t,editor_source_exclusion(b,e.join_path(root,"new folder"),true)==.Path)
        testing.expect(t,editor_source_exclusion(b,external)==.Path)
        refresh_index(b); await_reindexed_memory(t,b)
        testing.expect(t,b.cleanup_review.cache_hit)
    }

    check_portable_scope :: proc(t:^testing.T,a:^Editor,external:string) {
        await_reindexed_memory(t,a)
        if !testing.expect(t,a.catalog!=nil && a.cleanup_review.ready) { return }
        c:=a.catalog
        testing.expect_value(t,c.file_count,2) // main.odin and the external dependency
        testing.expect(t,e.catalog_entry(c,e.cat(c.root,"::hidden"))==nil)
        testing.expect(t,e.catalog_entry(c,e.cat(e.canonical_path(external),"::external"))!=nil)
        testing.expect(t,editor_source_exclusion(a,e.join_path(a.root,"hide.odin"))==.Path)
        testing.expect(t,editor_source_exclusion(a,e.join_path(a.root,"archive","old.odin"))==.Parent)
        testing.expect(t,editor_source_exclusion(a,e.join_path(external,"skip.odin"))==.Path)
        testing.expect(t,editor_source_exclusion(a,e.join_path(a.root,"main_test.odin"))==.Tests)
        if testing.expect_value(t,len(a.cleanup_review.index.allocations),1) {
            site:=a.cleanup_review.index.allocations[0].site
            testing.expect_value(t,c.entries[site.entry].name,"run")
        }
        snapshot:=build_memory_report(a,.Overview)
        rules:=snapshot.configuration.exclusions.paths
        if testing.expect_value(t,len(rules),3) {
            testing.expect(t,slice.contains(rules,"./hide.odin") && slice.contains(rules,"./archive") &&
                             slice.contains(rules,e.canonical_path(e.join_path(external,"skip.odin"))))
            testing.expect(t,os.is_absolute_path(c.analysis_settings.exclusions.paths[0]))
        }
        ensure_editor_tab(a); save_workspace(a); await_catalog_export(t,a)
        report:Exploration_Report
        data,err:=os.read_entire_file(catalog_save_path(a.root),context.allocator)
        if !testing.expect(t,err==nil && json.unmarshal(data,&report)==nil) { return }
        testing.expect(t,report.source_root==c.root && report.file_count==2)
        for d in report.declarations {
            testing.expect(t,d.name!="hidden" && d.name!="archived" && d.name!="skipped" && d.name!="check_item")
        }
        from,to:=e.cat(c.root,"::run"),e.cat(c.root,"::helper")
        live,exported:=false,false
        for edge in c.relations { if edge.from_key==from && edge.to_key==to { live=true } }
        for edge in report.relationships { if edge.from_key==from && edge.to_key==to { exported=true } }
        testing.expect(t,live && exported)
    }

    @test
    inherited_analysis_exclusions_follow_copies_and_moves :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        archive:=e.join_path(root,"archive"); external:=e.join_path(home,"project-library")
        for dir in ([]string{archive,external}) { testing.expect(t,os.make_directory_all(dir)==nil) }
        hidden:=e.join_path(root,"hide.odin"); skip:=e.join_path(external,"skip.odin")
        testing.expect(t,os.write_entire_file(hidden,"package sample\nhidden :: proc() { p:=new(int); _=p }")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(archive,"old.odin"),"package old\narchived :: proc() { p:=new(int); _=p }")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"main_test.odin"),"package sample\ncheck_item :: proc() {}")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(external,"dep.odin"),"package dep\nexternal :: proc() {}")==nil)
        testing.expect(t,os.write_entire_file(skip,"package dep\nskipped :: proc() { p:=new(int); _=p }")==nil)
        p:=e.new_project(); append(&p.config.library_roots,external)
        p.config.exclusions.paths=[]string{hidden,archive,skip}
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        await_reindexed_memory(t,a)
        testing.expect(t,!os.exists(analysis_scope_path(root)) && os.is_absolute_path(a.project.config.exclusions.paths[0]))
        set_analysis_exclusion(a,"",true)
        testing.expect_value(t,a.project.config.exclusions.paths[0],hidden)
        disk,msg:=read_analysis_scope(root,{})
        if !testing.expect(t,msg=="" && disk.tests && len(disk.paths)==3) { return }
        testing.expect(t,disk.paths[0]=="./hide.odin" && disk.paths[1]=="./archive" && disk.paths[2]==skip)
        check_portable_scope(t,a,external)
        thread.join(a.index_job.worker)
        duplicate:=e.join_path(home,"second copy")
        if !testing.expect(t,os.copy_directory_all(duplicate,root)==nil) { return }
        {
            b:=switch_test_open(t,home,duplicate); defer switch_test_close(b)
            check_portable_scope(t,b,external)
            set_analysis_exclusion(b,e.join_path(duplicate,"hide.odin"),false); await_reindexed_memory(t,b)
            testing.expect(t,e.catalog_entry(b.catalog,e.cat(b.catalog.root,"::hidden"))!=nil)
            refresh_index(a); check_portable_scope(t,a,external)
            testing.expect_value(t,save_analysis_exclusion(b,e.join_path(duplicate,"hide.odin"),true),"")
        }
        moved:=e.join_path(home,"new parent","renamed")
        testing.expect(t,os.make_directory(e.join_path(home,"new parent"))==nil)
        if !testing.expect(t,os.rename(duplicate,moved)==nil) { return }
        c:=switch_test_open(t,home,moved); defer switch_test_close(c)
        check_portable_scope(t,c,external)
    }

    @test
    explorer_exclusions_reindex_memory_and_survive_reopening :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        dir:=memory_cache_test_workspace(t)
        source:=e.join_path(dir,"project"); archive:=e.join_path(source,".build-archive")
        // Keep the shared prefix and dot directories, with an active basename.
        live:=e.join_path(source,".build-archive-live")
        local:=e.join_path(dir,"Odviser")
        for path in ([3]string{local,archive,live}) { testing.expect(t,os.make_directory_all(path)==nil) }
        archived:=e.join_path(archive,"old.odin"); neighbor:=e.join_path(live,"neighbor.odin")
        unit_test:=e.join_path(source,"main_test.odin"); entry:=e.join_path(source,"main.odin")
        write :: proc(t:^testing.T,path,body:string) { testing.expect(t,os.write_entire_file(path,body)==nil) }
        write(t,entry,"package fixture\nimport old \".build-archive\"\nkeep :: proc() { p:=new(int); free(p); old.leak() }")
        body :: "package old\nleak :: proc() { p:=new(int); _=p }"
        write(t,archived,body)
        write(t,neighbor,"package fixture\nneighbor :: proc() { p:=new(int); free(p) }")
        write(t,unit_test,"package fixture\ncheck_item :: proc() { p:=new(int); _=p }")

        a:=path_test_editor(source,ready=false); a.project=e.new_project(); a.local_root=local
        a.explore_only=true; a.include_tests=true
        mem.dynamic_arena_init(&a.session_arena)
        defer {
            path_test_close(a); e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store)
            mem.dynamic_arena_destroy(&a.session_arena); delete(a.status_owned,runtime.heap_allocator())
        }
        await_memory_review(a); v:=&a.cleanup_review
        lookup :: proc(a:^Editor,name:string)->int {
            for item,i in a.cleanup_review.index.allocations { if a.catalog.entries[item.site.entry].name==name { return i } }
            return -1
        }
        has_warning :: proc(a:^Editor,name:string)->bool {
            for w in a.cleanup_review.overview.warnings { if a.catalog.entries[w.site.entry].name==name { return true } }
            return false
        }
        if !testing.expect(t,lookup(a,"leak")>=0 && has_warning(a,"leak") && lookup(a,"check_item")>=0 && lookup(a,"neighbor")>=0) { return }
        dismiss_cleanup_review(v); await_memory_review(a); testing.expect(t,v.cache_hit)

        // Exclude the file and then its enclosing directory. Keep the file
        // rule when restoring the directory, even through an explicit import.
        set_analysis_exclusion(a,archived,true); await_reindexed_memory(t,a)
        testing.expect(t,!v.cache_hit && lookup(a,"leak")<0 && !has_warning(a,"leak"))
        unresolved:=false
        for rel in a.catalog.relations { if rel.kind==.Import && rel.label==".build-archive" { unresolved=rel.unresolved } }
        testing.expect(t,unresolved)
        set_analysis_exclusion(a,archive,true); await_reindexed_memory(t,a)
        if !testing.expect(t,!v.cache_hit && lookup(a,"neighbor")>=0 && lookup(a,"keep")>=0) { return }
        testing.expect(t,v.overview.allocations[lookup(a,"neighbor")].fate==.Released)
        document:=Source_Content{available=true,whole_file=true,file=archived,text=body,first_line=1}
        set_source_view_content(a,document)
        testing.expect(t,a.source_outline.excluded && len(a.source_outline.symbols)==0)
        row,_,found:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,archive))
        testing.expect(t,found && row.exclusion==.Path && !row.has_children)
        testing.expect(t,cleanup_tab_active(a))
        write(t,archived,body+"\n// edited while excluded")
        testing.expect_value(t,e.count_changed_sources(source,&a.catalog.analysis_settings,a.catalog.sources[:],verify_content=true,imported_directories=a.catalog.imported_directories[:]),0)
        dismiss_cleanup_review(v); await_memory_review(a); testing.expect(t,v.cache_hit)

        set_analysis_exclusion(a,"",true); await_reindexed_memory(t,a)
        testing.expect(t,lookup(a,"check_item")<0 && !has_warning(a,"check_item") && lookup(a,"neighbor")>=0)
        test_row,_,shown:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.File,unit_test))
        testing.expect(t,shown && test_row.exclusion==.Tests)
        set_analysis_exclusion(a,archive,false); await_reindexed_memory(t,a)
        testing.expect(t,lookup(a,"leak")<0 && lookup(a,"check_item")<0)
        set_analysis_exclusion(a,archived,false); await_reindexed_memory(t,a)
        testing.expect(t,lookup(a,"leak")>=0 && has_warning(a,"leak") && lookup(a,"check_item")<0)
        set_source_view_content(a,document)
        testing.expect(t,!a.source_outline.excluded && len(a.source_outline.symbols)>0)
        // Start a new catalog generation from the saved scope. Include tests
        // in the display so a hidden test cannot satisfy this assertion.
        refresh_index(a); await_reindexed_memory(t,a)
        testing.expect(t,v.cache_hit && lookup(a,"check_item")<0 && a.include_tests)
        set_analysis_exclusion(a,"",false); await_reindexed_memory(t,a)
        testing.expect(t,lookup(a,"check_item")>=0 && lookup(a,"leak")>=0)
        testing.expect(t,os.exists(e.join_path(source,".odviser","analysis-exclusions.json")))
        testing.expect(t,os.exists(e.index_cache_path(source)))
    }
}
