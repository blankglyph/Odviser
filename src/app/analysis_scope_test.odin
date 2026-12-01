package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    @test
    explorer_exclusions_reindex_memory_and_survive_reopening :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        dir:=memory_cache_test_workspace()
        source:=e.join_path(dir,"project"); archive:=e.join_path(source,".build-archive")
        local:=e.join_path(dir,"Odviser")
        for path in ([2]string{local,archive}) { testing.expect(t,os.make_directory_all(path)==nil) }
        archived:=e.join_path(archive,"old.odin"); neighbor:=e.join_path(source,".build-archive-live.odin")
        unit_test:=e.join_path(source,"main_test.odin"); entry:=e.join_path(source,"main.odin")
        write :: proc(t:^testing.T,path,body:string) { testing.expect(t,os.write_entire_file(path,body)==nil) }
        write(t,entry,"package fixture\nimport old \".build-archive\"\nkeep :: proc() { p:=new(int); free(p); old.leak() }")
        body :: "package old\nleak :: proc() { p:=new(int); _=p }"
        write(t,archived,body)
        write(t,neighbor,"package fixture\nneighbor :: proc() { p:=new(int); free(p) }")
        write(t,unit_test,"package fixture\ncheck_item :: proc() { p:=new(int); _=p }")

        a:=path_test_editor(source,ready=false); a.project=e.new_project(); a.local_root=local
        a.workspace_root=source; a.explore_only=true; a.include_tests=true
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
        testing.expect(t,os.exists(analysis_scope_path(local,source,source)) && !os.exists(e.join_path(source,".odviser","analysis-exclusions.json")))
        testing.expect(t,!os.exists(e.index_cache_path(source)))
    }
}
