package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import e "../engine"

when ODIN_TEST {
    @test
    project_save_simultaneous_editors :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        p:=e.new_project(); e.annotation(&p,"run").notes="original"
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        b:=switch_test_open(t,home,root); defer switch_test_close(b)
        rev:=a.persistence.revision
        testing.expect(t,rev.loaded && rev==b.persistence.revision)
        e.annotation(&a.project,"run").notes="editor A"; a.dirty=true
        e.annotation(&b.project,"run").notes="editor B"; b.dirty=true
        Writer :: struct { editor:^Editor, gate:sync.Barrier, conflict:bool }
        w:=Writer{editor=b}; sync.barrier_init(&w.gate,2)
        worker:=thread.create(proc(th:^thread.Thread) {
            w:=(^Writer)(th.data)
            arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
            context.allocator=mem.dynamic_arena_allocator(&arena)
            sync.barrier_wait(&w.gate)
            w.conflict=strings.contains(save_editor(w.editor,include_workspace=false),"changed on disk")
        })
        worker.data=&w; thread.start(worker)
        sync.barrier_wait(&w.gate)
        err:=save_editor(a,include_workspace=false)
        thread.join(worker); thread.destroy(worker)
        testing.expect(t,a.dirty!=b.dirty && w.conflict==b.dirty && strings.contains(err,"changed on disk")==a.dirty)
        loser:=a if a.dirty else b
        testing.expect(t,loser.persistence.revision==rev && loser.persistence.document_failed)
        saved,msg:=load_exploration_workspace(root)
        testing.expect(t,msg=="" && e.annotation(&saved,"run").notes==("editor A" if b.dirty else "editor B"))
        testing.expect(t,strings.contains(save_editor_on_leave(loser),"changed on disk") && loser.dirty)
    }

    @test
    project_save_change_after_staging :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=os.get_env("ODVISER_TEST_SAVE_PROJECT",context.allocator)
        if root!="" {
            s,err:=e.resolve_exploration(root)
            if !testing.expect(t,err=="" && e.annotation(&s.project,"run").notes=="original") { return }
            before:=s.revision
            e.annotation(&s.project,"run").notes="my draft"
            msg:=e.save_exploration_project(root,&s.project,&s.revision)
            testing.expectf(t,strings.contains(msg,"changed on disk") && s.revision==before,"Expected a conflict, got %s",msg)
            return
        }
        root=test_project_path(t)
        p:=e.new_project(); e.annotation(&p,"run").notes="original"
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        dir:=e.metadata_dir(root); path:=e.project_path(root)
        original:=exploration_test_bytes(t,path)
        changed,_:=strings.replace_all(original,"original","external")
        lock,io_err:=os.open(e.join_path(dir,"project.lock"),{.Read,.Write})
        if !testing.expect(t,io_err==nil) { return }
        defer if lock!=nil { os.close(lock) }
        if !testing.expect(t,e.lock_metadata_file(lock)) { return }
        exe,_:=os.get_executable_path(context.allocator)
        env,_:=os.environ(context.allocator)
        vars:=make([dynamic]string); append(&vars,..env); append(&vars,e.cat("ODVISER_TEST_SAVE_PROJECT=",root))
        child,err:=os.process_start({command=[]string{exe,"-tests:project_save_change_after_staging"},env=vars[:]})
        if !testing.expect(t,err==nil) { return }
        // The writer cannot publish until we release the lock. Replace the
        // source with a same-length external edit after the writer stages.
        staged:=false; start:=time.tick_now()
        for !staged && time.tick_since(start)<15*time.Second {
            runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
            files,_:=os.read_directory_by_path(dir,-1,context.temp_allocator)
            for file in files {
                if strings.has_prefix(file.name,".odviser-") && strings.has_suffix(file.name,".tmp") { staged=true; break }
            }
            if !staged { thread.yield() }
        }
        testing.expect(t,staged && changed!=original)
        testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)changed),"")
        os.close(lock); lock=nil
        state,wait_err:=os.process_wait(child,timeout=20*time.Second)
        if wait_err==.Timeout { _=os.process_kill(child); _,_=os.process_wait(child) }
        testing.expect(t,wait_err==nil && state.exit_code==0 && exploration_test_bytes(t,path)==changed)
        files,_:=os.read_directory_by_path(dir,-1,context.temp_allocator)
        for file in files { testing.expect(t,!strings.has_suffix(file.name,".tmp")) }
    }
}
