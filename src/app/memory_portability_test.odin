package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"
import sample "../../tests/fixtures/memory_runtime"

@test
memory_legacy_conflicts_and_changed_multiplicity_do_not_auto_accept :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=report_test_workspace(t)
    root:=e.join_path(base,"project")
    a:=report_test_open("tests/fixtures/memory_call_fates",root); defer report_test_close(a)
    report_test_select(t,a)
    i:=a.cleanup_review.item
    if !testing.expect(t,i>=0) { return }
    key:=memory_review_key(a,i)
    dir,_:=memory_review_directory(a)
    for name in ([]string{"first","second"}) {
        owner:=e.canonical_path(e.join_path(base,name))
        record:=Memory_Disposition{version=1,source_root=owner,anchor=memory_review_anchor(a,i),
                                   fingerprint=key,instances=1,reason=name,intentional=true}
        bytes,_:=json.marshal(record)
        testing.expect_value(t,e.write_metadata_file(e.join_path(dir,legacy_memory_review_name(owner,key)),bytes),"")
    }
    b:=report_test_open(root,root); defer report_test_close(b)
    report_test_select(t,b)
    item:=b.cleanup_review.item
    _,accepted:=memory_disposition(b,item)
    testing.expect(t,!accepted && strings.contains(b.cleanup_review.reviews.load_error,"Conflicting"))
    if !testing.expect(t,memory_save_disposition(b,item,"Chosen after review",true)) { return }
    record,ok:=memory_disposition(b,item)
    if !testing.expect(t,ok) { return }
    path:=e.join_path(dir,memory_review_name(key))
    record.instances+=1
    data,_:=json.marshal(record)
    testing.expect_value(t,e.write_metadata_file(path,data),"")
    c:=report_test_open(root,root); defer report_test_close(c)
    report_test_select(t,c)
    _,current:=memory_disposition(c,c.cleanup_review.item)
    testing.expect(t,!current && c.cleanup_review.reviews.load_error=="" && c.cleanup_review.reviews.records[key].reason=="Chosen after review")
    testing.expect_value(t,e.write_metadata_file(path,[]u8{'{'}),"")
    d:=report_test_open(root,root); defer report_test_close(d)
    report_test_select(t,d)
    _,recovered:=memory_disposition(d,d.cleanup_review.item)
    testing.expect(t,!recovered && d.cleanup_review.reviews.load_error!="")
    testing.expect(t,!memory_save_disposition(d,d.cleanup_review.item,"Do not overwrite",true) && report_test_text(t,path)=="{")
}

@test
memory_reviews_and_tracking_follow_project_copies :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=report_test_workspace(t)
    original:=e.join_path(base,"project")
    copy:=e.join_path(base,"other","copy")
    moved:=e.join_path(base,"other","relocated")
    renamed:=e.join_path(base,"other","renamed")
    snapshot:=sample.observe("first run",false)
    a:=report_test_open(TRACKING_FIXTURE,original); defer report_test_close(a)
    i:=tracking_test_warning(a,"skipped")
    if !testing.expect(t,i>=0 && memory_save_disposition(a,i,"Host owns this allocation",true)) { return }
    if !testing.expect(t,tracking_import(a,tracking_test_write(t,base,snapshot))) { return }
    key:=memory_review_key(a,i)
    leaf:=e.join_path("memory-reviews",memory_review_name(key))
    review:=e.join_path(e.metadata_dir(original),leaf)
    run,_:=tracking_path(a)
    saved:=report_test_text(t,review); observations:=report_test_text(t,run)
    testing.expect(t,!strings.contains(saved,e.canonical_path(original)) && e.same_path(run,e.join_path(e.metadata_dir(original),"tracking-snapshot.json")))
    copy_test_project(original,copy)
    for file in ([]string{leaf,"tracking-snapshot.json"}) {
        data:=report_test_text(t,e.join_path(e.metadata_dir(original),file))
        if !testing.expect_value(t,e.write_metadata_file(e.join_path(e.metadata_dir(copy),file),transmute([]u8)data),"") { return }
    }
    check :: proc(t:^testing.T,b:^Editor,reason,run,key:string)->int {
        memory_reviews_load(b); tracking_restore(b)
        item:=tracking_test_warning(b,"skipped")
        if !testing.expect(t,item>=0) { return -1 }
        d,ok:=memory_disposition(b,item)
        testing.expect(t,ok && d.reason==reason && d.fingerprint==key)
        o:=b.cleanup_review.tracking.overlay
        if !testing.expect(t,o!=nil && o.snapshot.run==run && o.matched==4) { return -1 }
        for group in o.groups { testing.expect(t,e.path_is_within(b.root,group.site.source.file)) }
        return item
    }
    {
        b:=report_test_open(copy,copy); defer report_test_close(b)
        item:=check(t,b,"Host owns this allocation","first run",key)
        if !testing.expect(t,item>=0 && memory_save_disposition(b,item,"Copy only",true)) { return }
        snapshot.run="copy run"
        testing.expect(t,tracking_import(b,tracking_test_write(t,base,snapshot)))
        _=check(t,a,"Host owns this allocation","first run",key)
        testing.expect(t,report_test_text(t,review)==saved && report_test_text(t,run)==observations)
    }
    if !testing.expect(t,os.rename(original,moved)==nil) { return }
    {
        b:=report_test_open(moved,moved); defer report_test_close(b)
        _=check(t,b,"Host owns this allocation","first run",key)
    }
    if !testing.expect(t,os.rename(moved,renamed)==nil) { return }
    {
        b:=report_test_open(renamed,renamed); defer report_test_close(b)
        _=check(t,b,"Host owns this allocation","first run",key)
    }
    {
        b:=report_test_open(copy,copy); defer report_test_close(b)
        _=check(t,b,"Copy only","copy run",key)
    }
    // A new build invalidates both the decision and the tracking match.
    {
        b:=report_test_open(copy,copy); defer report_test_close(b)
        append(&b.project.config.defines,"DIFFERENT=true")
        b.catalog=new(e.Catalog); b.catalog^=e.build_catalog(copy,&b.project.config)
        await_memory_review(b)
        memory_reviews_load(b); tracking_restore(b)
        _,accepted:=memory_disposition(b,tracking_test_warning(b,"skipped"))
        o:=b.cleanup_review.tracking.overlay
        testing.expect(t,!accepted && o!=nil && o.matched==0 && o.groups[0].match=="Build target or defines differ")
    }
    file:=e.join_path(copy,"workload.odin")
    changed,_:=strings.replace_all(report_test_text(t,file),"if enabled { p:=new(int,a)","if enabled { p:=new(i32,a)")
    if !testing.expect(t,os.write_entire_file(file,changed)==nil) { return }
    b:=report_test_open(copy,copy); defer report_test_close(b)
    memory_reviews_load(b); tracking_restore(b)
    item:=tracking_test_warning(b,"skipped")
    if !testing.expect(t,item>=0) { return }
    _,accepted:=memory_disposition(b,item)
    testing.expect(t,!accepted && b.cleanup_review.reviews.records[key].reason=="Copy only")
    o:=b.cleanup_review.tracking.overlay
    testing.expect(t,o!=nil && o.matched==0 && o.groups[0].match=="Source changed since this run")
}

@test
legacy_memory_decisions_and_runs_survive_moving :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=report_test_workspace(t); old:=e.join_path(base,"old"); moved:=e.join_path(base,"moved")
    snapshot:=sample.observe("legacy",false)
    key,legacy_leaf:string
    {
        a:=report_test_open(TRACKING_FIXTURE,old); defer report_test_close(a)
        i:=tracking_test_warning(a,"skipped")
        if !testing.expect(t,i>=0) { return }
        key=strings.clone(memory_review_key(a,i))
        root:=e.canonical_path(old)
        record:=Memory_Disposition{version=1,source_root=root,anchor=memory_review_anchor(a,i),fingerprint=key,
            intentional=true,instances=1,reason="Legacy reason",file="workload.odin",procedure="skipped"}
        dir,_:=memory_review_directory(a)
        data,_:=json.marshal(record)
        legacy_leaf=legacy_memory_review_name(root,key)
        testing.expect_value(t,e.write_metadata_file(e.join_path(dir,legacy_leaf),data),"")
        when ODIN_OS==.Windows { root=strings.to_lower(root) }
        name:=fmt.aprintf("tracking-%s.json",memory_digest(root)[:32])
        bytes,_:=json.marshal(snapshot)
        testing.expect_value(t,e.write_metadata_file(e.join_path(e.metadata_dir(old),name),bytes),"")
    }
    if !testing.expect(t,os.rename(old,moved)==nil) { return }
    {
        b:=report_test_open(moved,moved); defer report_test_close(b)
        memory_reviews_load(b); tracking_restore(b)
        item:=tracking_test_warning(b,"skipped"); d,ok:=memory_disposition(b,item)
        testing.expect(t,ok && d.reason=="Legacy reason")
        o:=b.cleanup_review.tracking.overlay
        testing.expect(t,o!=nil && o.snapshot.run=="legacy" && o.matched==4)
        testing.expect(t,memory_save_disposition(b,item,d.reason,false))
        dir,_:=memory_review_directory(b)
        testing.expect(t,os.exists(e.join_path(dir,legacy_leaf)) && os.exists(e.join_path(dir,memory_review_name(key))))
    }
    snapshot.run="second legacy"
    bytes,_:=json.marshal(snapshot)
    testing.expect_value(t,e.write_metadata_file(e.join_path(e.metadata_dir(moved),"tracking-0123456789abcdef0123456789abcdef.json"),bytes),"")
    {
        b:=report_test_open(moved,moved); defer report_test_close(b)
        memory_reviews_load(b); tracking_restore(b)
        _,accepted:=memory_disposition(b,tracking_test_warning(b,"skipped"))
        testing.expect(t,!accepted && len(b.cleanup_review.reviews.records)==0,"An older decision must not revive a reopened finding")
        testing.expect(t,b.cleanup_review.tracking.overlay==nil && strings.contains(b.status,"Multiple older"))
        snapshot.run="explicit"
        testing.expect(t,tracking_import(b,tracking_test_write(t,base,snapshot)))
    }
    c:=report_test_open(moved,moved); defer report_test_close(c)
    tracking_restore(c); o:=c.cleanup_review.tracking.overlay
    testing.expect(t,o!=nil && o.snapshot.run=="explicit" && o.matched==4)
}
