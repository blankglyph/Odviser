package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:testing"
import e "../engine"

// An arena retires the entire previous block, including any trailing padding.
// Count that space, but exclude reusable blocks returned by free_all.
review_occupied :: proc(arena:^mem.Dynamic_Arena)->int {
    return len(arena.used_blocks)*arena.block_size + int(uintptr(arena.current_pos)-uintptr(arena.current_block))
}

// Exercise both the analysis arena and the optional narrower scope arena.
// Reset frame storage after each action just as the editor does.
@test
memory_review_replacement_storage :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=report_test_workspace(t)
    a:=report_test_open(TRACKING_FIXTURE,root); defer report_test_close(a)
    v:=&a.cleanup_review
    memory_scope_prepare(a)
    i:=tracking_test_warning(a,"skipped"); other:=tracking_test_warning(a,"retained")
    if !testing.expect(t,i>=0 && other>=0) { return }
    if !testing.expect(t,memory_save_disposition(a,other,"Independent",true) && memory_save_disposition(a,i,"Initial",true)) { return }
    snapshot:=build_memory_report(a,.Overview)
    key:=memory_review_key(a,i)
    index,scope:=review_occupied(&v.index_arena),review_occupied(&v.scope.arena)
    outband:=len(v.index_arena.out_band_allocations)+len(v.scope.arena.out_band_allocations)
    {
        scratch:mem.Dynamic_Arena
        heap:=runtime.heap_allocator()
        mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
        context.temp_allocator=mem.dynamic_arena_allocator(&scratch)
        for n in 0..<48 {
            reason:="A" if n%2==0 else "The second reason is much longer"
            if !testing.expect(t,begin_review_draft(a,i)) { return }
            text_set(&a.review_draft.reason,reason)
            if !testing.expect(t,memory_save_disposition(a,i,text_get(&a.review_draft.reason),true),a.status) { return }
            mem.dynamic_arena_free_all(&scratch)
            record,ok:=memory_disposition(a,i)
            if !testing.expect(t,ok && record.reason==reason && record.revision=="" && record.procedure=="skipped") { return }
            if n%4==0 {
                testing.expect(t,memory_save_disposition(a,i,record.reason,false))
                testing.expect(t,len(v.reviews.records)==1 && len(v.reviews.revisions)==2)
            }
            testing.expect(t,reload_memory_review(a,i))
            mem.dynamic_arena_free_all(&scratch)
        }
    }
    testing.expect_value(t,review_occupied(&v.index_arena),index)
    testing.expect_value(t,review_occupied(&v.scope.arena),scope)
    testing.expect_value(t,len(v.index_arena.out_band_allocations)+len(v.scope.arena.out_band_allocations),outband)
    testing.expect(t,len(v.reviews.records)==2 && len(v.reviews.revisions)==2)
    independent,ok:=memory_disposition(a,other)
    testing.expect(t,ok && independent.reason=="Independent")
    found:=false
    for row in snapshot.rows { if row.fingerprint==key { found=row.reason=="Initial" } }
    testing.expect(t,found,"Export snapshot keeps its own reason across edits")
    entry:=v.overview.warnings[i].site.entry
    memory_scope_apply(a,{kind=.Entry,entry=entry}); memory_reviews_load(a)
    memory_scope_apply(a,{}); memory_reviews_load(a)
    current,accepted:=memory_disposition(a,i)
    testing.expect(t,accepted && current.reason=="The second reason is much longer")
}

@test
memory_review_storage_conflicts_and_retries :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=report_test_workspace(t)
    a:=report_test_open(TRACKING_FIXTURE,root); defer report_test_close(a)
    i:=tracking_test_warning(a,"skipped")
    if !testing.expect(t,memory_save_disposition(a,i,"Initial",true)) { return }
    b:=report_test_open(root,root); defer report_test_close(b)
    j:=tracking_test_warning(b,"skipped"); memory_reviews_load(b)
    dir,_:=memory_review_directory(b); lock:=e.join_path(dir,"reviews.lock")
    start:=review_occupied(&b.cleanup_review.index_arena)
    for n in 0..<8 {
        testing.expect(t,begin_review_draft(b,j))
        text_set(&b.review_draft.reason,"Cancelled"); discard_review_draft(b)
        testing.expect(t,begin_review_draft(b,j))
        text_set(&b.review_draft.reason,"Retry")
        if !testing.expect(t,memory_save_disposition(a,i,"New revision",true)) { return }
        testing.expect(t,!memory_save_disposition(b,j,text_get(&b.review_draft.reason),true) && b.review_draft.conflict)
        if !testing.expect(t,reload_memory_review(b,j) && text_get(&b.review_draft.reason)=="Retry") { return }
        if !testing.expect(t,os.remove(lock)==nil && os.make_directory_all(lock)==nil) { return }
        testing.expect(t,!memory_save_disposition(b,j,text_get(&b.review_draft.reason),true) && review_draft_pending(b))
        if !testing.expect(t,os.remove(lock)==nil && memory_save_disposition(b,j,text_get(&b.review_draft.reason),true)) { return }
        testing.expect(t,reload_memory_review(a,i))
    }
    testing.expect_value(t,review_occupied(&b.cleanup_review.index_arena),start)
    testing.expect(t,!review_draft_pending(b) && len(b.cleanup_review.reviews.records)==1)
}
