package main

import "base:runtime"
import "core:encoding/json"
import "core:mem"
import "core:thread"
import "core:os"
import "core:testing"
import "core:time"
import e "../engine"

when ODIN_TEST {
    @test
    memory_cache_conditions_outlive_analysis_scratch :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t)
        if !testing.expect(t,os.make_directory_all(root)==nil) { return }
        source :: `package fixture
import "core:mem"
run :: proc() {
    pool:mem.Dynamic_Arena
    mem.dynamic_arena_init(&pool)
    _=new(int,mem.dynamic_arena_allocator(&pool))
    mem.dynamic_arena_free_all(&pool)
}
`
        if !testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),source)==nil) { return }
        catalog:=e.build_catalog(root,&e.Config{odin_root=ODIN_ROOT})
        idx:=e.build_cleanup_index(&catalog,false)
        overview:=e.memory_overview(&idx,&catalog)
        c:=&idx.conditions
        if !testing.expect(t,len(c.nodes)>0 && len(c.sizes)==len(c.nodes)) { return }
        if !testing.expect(t,c.sizes.allocator.data==context.allocator.data) { return }
        cache:=e.memory_cache_path(root,false)
        key:=e.memory_cache_key(&catalog,false)
        testing.expect(t,e.save_memory_cache(cache,key,&idx,&overview))
        restored:e.Cleanup_Index; result:e.Memory_Overview
        if !testing.expect(t,e.load_memory_cache(cache,key,&restored,&result)) { return }
        testing.expect_value(t,string(restored.conditions.sizes[:]),string(c.sizes[:]))
    }

    memory_cache_test_workspace :: proc(t:^testing.T) -> string {
        return test_project_path(t)
    }

    await_reindexed_memory :: proc(t:^testing.T,a:^Editor) {
        for _ in 0..<5000 {
            service_index_job(a); prepare_cleanup_review(a)
            if a.cleanup_review.ready { return }
            time.sleep(time.Millisecond)
        }
        testing.expect(t,false,"reindexed overview did not become ready")
    }

    // Serialize while the owning arena is still live. The next open destroys
    // that arena, so pointer equality cannot make a round trip appear correct.
    memory_cache_test_rows :: proc(t:^testing.T,v:^Cleanup_Review_View) -> string {
        lookup:=e.memory_evidence_index(&v.index,&v.overview)
        paths:[dynamic]e.Memory_Evidence
        Outcome :: struct { index,allocator,call,boundary,replacement:int, fate:e.Memory_Fate, lifetime:e.Memory_Lifetime_Evidence, result:string, limited:bool, callers:[dynamic]int }
        outcomes:[dynamic]Outcome
        for &allocation,i in v.overview.allocations {
            for x,j in allocation.outcomes {
                row:=Outcome{index=i,allocator=x.allocator,call=x.call,boundary=x.boundary,replacement=x.replacement,fate=x.fate,lifetime=x.lifetime,result=x.result,limited=x.limited}
                for p:=x.path; p!=nil; p=p.outer { append(&row.callers,p.call) }
                append(&outcomes,row)
                append(&paths,e.memory_evidence(&lookup,{kind=.Outcome,index=i,outcome=j}))
            }
        }
        for _,i in v.overview.warnings { append(&paths,e.memory_evidence(&lookup,{kind=.Warning,index=i})) }
        rows:=struct {
            outcomes:[]Outcome, warnings:[]e.Memory_Warning, paths:[]e.Memory_Evidence,
        }{outcomes[:],v.overview.warnings[:],paths[:]}
        data,err:=json.marshal(rows); testing.expectf(t,err==nil && len(data)>0,"encoding comparison rows: %v",err)
        return string(data)
    }

    @test
    memory_cache_restores_caller_specific_findings_and_graph_witnesses :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        project:=memory_cache_test_workspace(t)
        copy_test_project("tests/fixtures/memory_call_fates",project)
        a:=path_test_editor(project,ready=false); defer path_test_close(a)
        a.local_root=e.absolute_path("."); a.explore_only=true
        v:=&a.cleanup_review
        await_memory_review(a)
        if !testing.expect(t,v.ready && !v.cache_hit && len(v.overview.warnings)>0) { return }
        fresh:=memory_cache_test_rows(t,v)
        cache_dir:=e.join_path(project,".odviser","cache")
        ignore:=e.join_path(cache_dir,".gitignore")
        testing.expect(t,os.exists(ignore) && os.exists(e.join_path(cache_dir,"memory.bin")))
        testing.expect(t,!os.exists(e.join_path(cache_dir,"memory-tests.bin")))
        dismiss_cleanup_review(v); await_memory_review(a)
        if !testing.expect(t,v.ready && v.cache_hit) { return }
        testing.expect(t,memory_cache_test_rows(t,v)==fresh)
        path_test_click(t,a,path_test_overview,"Warnings (")
        path_test_click(t,a,path_test_overview,"leaked   ·")
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"two_callers","remember()",.Result)

        dismiss_cleanup_review(v); a.include_tests=true; await_memory_review(a)
        testing.expect(t,v.ready && !v.cache_hit)
        testing.expect(t,os.exists(e.join_path(cache_dir,"memory-tests.bin")))
        dismiss_cleanup_review(v); a.include_tests=false; await_memory_review(a)
        testing.expect(t,v.ready && v.cache_hit)

        path:=e.memory_cache_path(a.root,false)
        data,err:=os.read_entire_file(path,context.allocator)
        if !testing.expect(t,err==nil && len(data)>0) { return }
        data[len(data)-1]~=1
        testing.expect(t,os.write_entire_file(path,data)==nil)
        dismiss_cleanup_review(v); await_memory_review(a)
        testing.expect(t,v.ready && !v.cache_hit)
        dismiss_cleanup_review(v); await_memory_review(a)
        testing.expect(t,v.ready && v.cache_hit)
        dismiss_cleanup_review(v)
        if !testing.expect(t,os.remove_all(cache_dir)==nil) { return }
        await_memory_review(a)
        testing.expect(t,v.ready && !v.cache_hit && os.exists(ignore) && os.exists(path))
        testing.expect(t,memory_cache_test_rows(t,v)==fresh)
    }

    @test
    memory_cache_reindexes_external_edits_and_invalidates_build_settings :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=memory_cache_test_workspace(t); source:=e.join_path(root,"source")
        testing.expect(t,os.make_directory_all(source)==nil)
        path:=e.join_path(source,"main.odin")
        project:=e.new_project()
        project.config.target="windows_amd64"
        prefix :: "package fixture\nFEATURE :: #config(CACHE_FEATURE,false)\nrun :: proc() { p:=new(int); "
        suffix :: "\nwhen FEATURE && ODIN_OS==.Windows { free(p) }\n}\n"
        before:=prefix+"free(p)"+suffix
        after :=prefix+"_ = p  "+suffix
        testing.expect_value(t,len(before),len(after))
        testing.expect(t,os.write_entire_file(path,before)==nil)
        a:=path_test_editor(source,ready=false)
        // Exercise the ordinary external-project picker layout using two
        // sibling directories inside Odviser. Only the source is in-place.
        a.local_root=e.join_path(root,"Odviser"); a.explore_only=true
        testing.expect(t,os.make_directory_all(a.local_root)==nil)
        cache:=editor_memory_cache_path(a)
        testing.expect(t,cache==e.memory_cache_path(source,false))
        a.project=project; a.catalog^=e.build_catalog(source,&project.config)
        mem.dynamic_arena_init(&a.session_arena)
        defer {
            path_test_close(a); e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store)
            mem.dynamic_arena_destroy(&a.session_arena); delete(a.status_owned,runtime.heap_allocator())
        }
        v:=&a.cleanup_review
        await_memory_review(a)
        if !testing.expect(t,len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Released) { return }
        dismiss_cleanup_review(v); await_memory_review(a)
        if !testing.expect(t,v.cache_hit) { return }
        testing.expect(t,os.exists(cache) && !os.exists(e.join_path(a.local_root,"build","memory-cache")))
        stat,_:=os.stat(path,context.allocator)
        testing.expect(t,os.write_entire_file(path,after)==nil)
        testing.expect(t,os.chtimes(path,stat.access_time,stat.modification_time)==nil)
        dismiss_cleanup_review(v); await_memory_review(a)
        if !testing.expect(t,!v.ready && a.index_job!=nil,"an edited source must retire the installed catalog") { return }
        await_reindexed_memory(t,a)
        if !testing.expect(t,!v.cache_hit && len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Unreleased) { return }
        dismiss_cleanup_review(v); await_memory_review(a); testing.expect(t,v.cache_hit)
        extra:=e.join_path(source,"more.odin")
        testing.expect(t,os.write_entire_file(extra,"package fixture\nsecond :: proc() { p:=new(int); free(p) }\n")==nil)
        dismiss_cleanup_review(v); await_reindexed_memory(t,a)
        testing.expect(t,!v.cache_hit && len(v.overview.allocations)==2)
        testing.expect(t,os.remove(extra)==nil)
        dismiss_cleanup_review(v); await_reindexed_memory(t,a)
        testing.expect(t,!v.cache_hit && len(v.overview.allocations)==1)

        // Unchanged sources and declaration order, different build inputs.
        for i in 0..<3 {
            switch i {
            case 0: append(&a.project.config.defines,"CACHE_FEATURE=true")
            case 1: a.project.config.target="linux_amd64"
            case 2: a.project.config.compiler="different-compiler"
            }
            refresh_index(a); await_reindexed_memory(t,a)
            if !testing.expect(t,a.catalog!=nil) { return }
            testing.expect_value(t,a.catalog.build_target,a.project.config.target)
            testing.expect_value(t,a.catalog.analysis_settings.compiler,a.project.config.compiler)
            testing.expect(t,len(a.catalog.build_defines)==1 && a.catalog.build_defines[0]=="CACHE_FEATURE=true")
            testing.expect(t,v.ready && !v.cache_hit)
            expected:e.Memory_Fate=.Released if i==0 else .Unreleased
            testing.expect(t,len(v.overview.allocations)==1 && v.overview.allocations[0].fate==expected)
            dismiss_cleanup_review(v); await_memory_review(a); testing.expect(t,v.cache_hit)
            testing.expect(t,len(v.overview.allocations)==1 && v.overview.allocations[0].fate==expected)
        }
    }

    @test
    memory_refresh_supersedes_published_index_and_pending_results :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=memory_cache_test_workspace(t)
        if !testing.expect(t,os.make_directory_all(root)==nil) { return }
        path:=e.join_path(root,"main.odin")
        source :: "package fixture\nFEATURE :: #config(CACHE_FEATURE,false)\nrun :: proc() { p:=new(int); when FEATURE { free(p) } }\n"
        if !testing.expect(t,os.write_entire_file(path,source)==nil) { return }
        a:=path_test_editor(root,ready=false)
        a.project=e.new_project(); a.catalog=nil; a.explore_only=true; a.local_root=root
        mem.dynamic_arena_init(&a.session_arena)
        defer {
            path_test_close(a); e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store)
            clear_editor_history(a); release_document_arena(a)
            mem.dynamic_arena_destroy(&a.session_arena); delete(a.status_owned,runtime.heap_allocator())
        }
        // Publish a real catalog and hold the worker in the post-publication
        // window until retirement, without blocking other tests' cache writers.
        heap:=runtime.default_context().allocator
        j:=new(e.Job,heap); a.index_job=j
        mem.dynamic_arena_init(&j.arena,heap,heap)
        j.kind=.Index; j.root=a.root; j.config=a.project.config; j.syntax_store=&a.syntax_store
        e.begin_source_guard(&j.source_guard,j.root,&j.config,&j.scope_guard)
        j.worker=thread.create(proc(worker:^thread.Thread) {
            job:=(^e.Job)(worker.data)
            context.allocator=mem.dynamic_arena_allocator(&job.arena)
            e.build_catalog_into(&job.catalog,job.root,&job.config,job,"",&job.syntax)
            for !e.is_stopping(job) { thread.yield() }
        })
        j.worker.data=j; thread.start(j.worker)
        await_reindexed_memory(t,a)
        v:=&a.cleanup_review
        if !testing.expect(t,a.catalog==&j.catalog && !e.job_done(j) && len(v.overview.allocations)==1 &&
                             v.overview.allocations[0].fate==.Unreleased) { return }
        checkpoint(a)
        append(&a.project.config.defines,"CACHE_FEATURE=true")
        refresh_index(a)
        if !testing.expect(t,a.catalog==nil && !v.ready && v.pending==nil) { return }
        await_reindexed_memory(t,a)
        testing.expect(t,!v.cache_hit && len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Released)

        // An old cache hit can finish before the UI polls it. Undo must
        // discard that result even if the new job reuses the catalog address.
        dismiss_cleanup_review(v); prepare_cleanup_review(a)
        if !testing.expect(t,v.pending!=nil) { return }
        thread.join(v.pending.worker)
        testing.expect(t,v.pending.cache_hit)
        menu_history_step(a,false)
        if !testing.expect(t,a.catalog==nil && v.pending==nil) { return }
        await_reindexed_memory(t,a)
        testing.expect(t,len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Unreleased)
        menu_history_step(a,true); await_reindexed_memory(t,a)
        testing.expect(t,len(v.overview.allocations)==1 && v.overview.allocations[0].fate==.Released)
    }
}
