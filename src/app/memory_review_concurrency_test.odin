package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import e "../engine"

@test
memory_review_stale_reason_and_reopen :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.join_path(report_test_workspace(t),"project")
    a:=report_test_open("tests/fixtures/memory_call_fates",root); defer report_test_close(a)
    report_test_select(t,a); i:=a.cleanup_review.item
    if !testing.expect(t,memory_save_disposition(a,i,"Original",true)) { return }
    b:=report_test_open(root,root); defer report_test_close(b)
    report_test_select(t,b); j:=b.cleanup_review.item
    before,accepted:=memory_disposition(b,j)
    if !testing.expect(t,accepted && before.reason=="Original") { return }
    path_test_click(t,b,path_test_details,"Review finding",true)
    draft:=&b.cleanup_review.reviews.reason
    text_set(draft,"B's draft")
    testing.expect(t,memory_save_disposition(a,i,"A's revision",true))
    dir,_:=memory_review_directory(a); path:=e.join_path(dir,memory_review_name(before.fingerprint))
    saved:=report_test_text(t,path)
    path_test_click(t,b,path_test_details,"Mark intentional",true)
    testing.expectf(t,report_test_text(t,path)==saved && text_get(draft)=="B's draft","Stale reason edit: %s",b.status)
    testing.expect(t,strings.contains(b.status,"changed"))
    testing.expect(t,!memory_save_disposition(b,j,before.reason,false))
    testing.expect_value(t,report_test_text(t,path),saved)
    path_test_click(t,b,path_test_details,"Reload latest review and keep draft",true)
    latest,ok:=memory_disposition(b,j)
    testing.expect(t,ok && latest.reason=="A's revision" && text_get(draft)=="B's draft")
    path_test_click(t,b,path_test_details,"Mark intentional",true)
    revised,updated:=memory_disposition(b,j)
    testing.expect(t,updated && revised.reason=="B's draft")
    testing.expect(t,!memory_save_disposition(a,i,"A's revision",false))
    testing.expect(t,memory_save_disposition(b,j,revised.reason,false))
    testing.expect(t,!memory_save_disposition(a,i,"Stale after reopen",true))
    testing.expect(t,reload_memory_review(a,i))
    _,still_accepted:=memory_disposition(a,i)
    testing.expect(t,!still_accepted)
    c:=report_test_open(root,root); defer report_test_close(c)
    report_test_select(t,c)
    testing.expect(t,memory_save_disposition(c,c.cleanup_review.item,"New decision",true))
    testing.expect(t,!memory_save_disposition(a,i,"Old reopened state",true))
}

@test
memory_review_build_identity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.join_path(report_test_workspace(t),"project")
    a:=report_test_open(TRACKING_FIXTURE,root); defer report_test_close(a)
    i:=tracking_test_warning(a,"skipped")
    if !testing.expect(t,memory_save_disposition(a,i,"Same evidence",true)) { return }
    for setting in ([]string{"compiler","defines","tests"}) {
        b:=path_test_editor(root,ready=false); defer report_test_close(b)
        b.project.config={compiler="other-odin",odin_root=ODIN_ROOT}
        if setting=="defines" { append(&b.project.config.defines,"REVIEW_TEST=true") }
        b.include_tests=setting=="tests"
        b.catalog^=e.build_catalog(root,&b.project.config)
        await_memory_review(b); memory_reviews_load(b)
        j:=tracking_test_warning(b,"skipped")
        if !testing.expect(t,j>=0) { return }
        _,accepted:=memory_disposition(b,j)
        testing.expectf(t,accepted==(setting=="compiler"),"Unexpected review match for %s",setting)
    }
}

@test
memory_review_deletion_replacement_and_lock_failure :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.join_path(report_test_workspace(t),"project")
    a:=report_test_open(TRACKING_FIXTURE,root); defer report_test_close(a)
    b:=report_test_open(root,root); defer report_test_close(b)
    i:=tracking_test_warning(a,"skipped"); j:=tracking_test_warning(b,"skipped")
    memory_reviews_load(a); memory_reviews_load(b)
    dir,_:=memory_review_directory(a); lock:=e.join_path(dir,"reviews.lock")
    testing.expect(t,os.make_directory_all(lock)==nil)
    testing.expect(t,!memory_save_disposition(a,i,"Initial",true) && strings.contains(a.status,"lock"))
    testing.expect(t,os.remove(lock)==nil)
    if !testing.expect(t,memory_save_disposition(a,i,"Initial",true)) { return }
    path:=e.join_path(dir,memory_review_name(memory_review_key(a,i)))
    original:=report_test_text(t,path)
    testing.expect(t,!memory_save_disposition(b,j,"Concurrent creation",true))
    testing.expect(t,reload_memory_review(b,j))
    testing.expect(t,os.remove(path)==nil)
    testing.expect(t,!memory_save_disposition(a,i,"Deleted",true) && !os.exists(path))
    testing.expect(t,reload_memory_review(a,i) && memory_save_disposition(a,i,"Initial",true))
    // Identical evidence, decision and reason, but a new publication.
    testing.expect(t,report_test_text(t,path)!=original && !memory_save_disposition(b,j,"Stale",true))
    testing.expect(t,reload_memory_review(b,j))
    changed,_:=strings.replace_all(report_test_text(t,path),"Initial","Outside")
    testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)changed),"")
    testing.expect(t,!memory_save_disposition(b,j,"Stale",true) && report_test_text(t,path)==changed)
    testing.expect(t,reload_memory_review(b,j) && memory_save_disposition(b,j,"Retried",true))
}

// Both processes have read the same snapshot before the parent opens the gate.
// Neither successful publication nor a conflict depends on which one wins.
review_test_wait :: proc(path:string)->bool {
    start:=time.tick_now()
    for !os.exists(path) {
        if time.tick_since(start)>20*time.Second { return false }
        time.sleep(time.Millisecond)
    }
    return true
}

@test
memory_review_process_race :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=os.get_env("ODVISER_TEST_REVIEW_PROJECT",context.allocator)
    child:=root!=""
    if !child {
        root=e.join_path(report_test_workspace(t),"project")
        copy_test_project(TRACKING_FIXTURE,root)
    }
    a:=report_test_open(root,root); defer report_test_close(a)
    i:=tracking_test_warning(a,"skipped")
    if !testing.expect(t,i>=0) { return }
    memory_reviews_load(a)
    process:os.Process
    if !child {
        exe,_:=os.get_executable_path(context.allocator)
        env,_:=os.environ(context.allocator)
        vars:=make([dynamic]string); append(&vars,..env); append(&vars,e.cat("ODVISER_TEST_REVIEW_PROJECT=",root))
        p,err:=os.process_start({command=[]string{exe,"-tests:memory_review_process_race"},env=vars[:]})
        if !testing.expectf(t,err==nil,"Could not launch review writer: %v",err) { return }
        process=p
    }
    defer if !child {
        state,err:=os.process_wait(process,timeout=25*time.Second)
        if err==.Timeout { _=os.process_kill(process); _,_=os.process_wait(process) }
        testing.expectf(t,err==nil && state.exit_code==0,"Review writer failed: %v / %v",err,state.exit_code)
    }
    for phase in ([]string{"create","update"}) {
        ready:=e.join_path(root,e.cat(phase,".ready")); go:=e.join_path(root,e.cat(phase,".go"))
        result:=e.join_path(root,e.cat(phase,".result"))
        if phase=="update" && !testing.expect(t,reload_memory_review(a,i)) { return }
        if child {
            if !testing.expect(t,os.write_entire_file(ready,"ready")==nil && review_test_wait(go)) { return }
        } else {
            if !testing.expect(t,review_test_wait(ready) && os.write_entire_file(go,"go")==nil) { return }
        }
        reason:=e.cat(phase," child" if child else " parent")
        won:=memory_save_disposition(a,i,reason,true)
        testing.expectf(t,won || strings.contains(a.status,"changed"),"Unexpected save failure: %s",a.status)
        if child {
            // A marker signals completion. The parent reads the result file
            // only after the child's file handle has closed.
            outcome:="won" if won else "lost"
            testing.expect(t,os.write_entire_file(result,outcome)==nil)
            testing.expect(t,os.write_entire_file(e.cat(result,".ready"),"ready")==nil)
        } else {
            if !testing.expect(t,review_test_wait(e.cat(result,".ready"))) { return }
            testing.expect_value(t,report_test_text(t,result),"lost" if won else "won")
            testing.expect(t,reload_memory_review(a,i))
            record,accepted:=memory_disposition(a,i)
            testing.expect(t,accepted && record.reason==e.cat(phase," parent" if won else " child"))
        }
    }
}

@test
memory_review_simultaneous_editors :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.join_path(report_test_workspace(t),"project")
    a:=report_test_open(TRACKING_FIXTURE,root); defer report_test_close(a)
    i:=tracking_test_warning(a,"skipped")
    if !testing.expect(t,memory_save_disposition(a,i,"Initial",true)) { return }
    b:=report_test_open(root,root); defer report_test_close(b)
    memory_reviews_load(b); j:=tracking_test_warning(b,"skipped")
    barrier:sync.Barrier; sync.barrier_init(&barrier,2)
    Writer :: struct { editor:^Editor, item:int, gate:^sync.Barrier, won:bool }
    other:=Writer{b,j,&barrier,false}
    worker:=thread.create(proc(t:^thread.Thread) {
        w:=(^Writer)(t.data)
        sync.barrier_wait(w.gate)
        w.won=memory_save_disposition(w.editor,w.item,"Revised",true)
    })
    worker.data=&other; thread.start(worker)
    sync.barrier_wait(&barrier)
    reopened:=memory_save_disposition(a,i,"Initial",false)
    thread.join(worker); thread.destroy(worker)
    testing.expectf(t,reopened!=other.won,"Editor A: %s, B: %s",a.status,b.status)
    testing.expect(t,strings.contains(b.status if reopened else a.status,"changed"))
    testing.expect(t,reload_memory_review(a,i))
    saved,accepted:=memory_disposition(a,i)
    testing.expect(t,accepted==other.won && (!accepted || saved.reason=="Revised"))
}
