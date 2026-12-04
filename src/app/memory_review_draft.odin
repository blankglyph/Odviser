package main

import ui "../ui"

// One in-progress review per project window. All values are owned by the
// workspace, including the three SHA-256 hex digests. Never keep pointers
// into an analysis arena or accept a new disk revision just by reindexing.
Memory_Review_Draft :: struct {
    reason,original:Text_Buffer,
    key,anchor,revision:[64]u8,
    instances:int,
    conflict:bool,
}

review_draft_pending :: proc(a:^Editor)->bool {
    d:=&a.review_draft
    return d.instances>0 && (d.conflict || text_get(&d.reason)!=text_get(&d.original))
}

review_revision :: proc(digest:string)->(result:[64]u8) {
    copy(result[:],transmute([]u8)digest)
    return
}

review_draft_matches :: proc(a:^Editor,i:int)->bool {
    d:=&a.review_draft; r:=&a.cleanup_review.reviews
    key:=r.keys[i]
    return d.instances>0 && key==string(d.key[:]) && r.anchors[i]==string(d.anchor[:]) &&
           len(r.candidates[key])==d.instances
}

discard_review_draft :: proc(a:^Editor) {
    a.review_draft={}
    r:=&a.cleanup_review.reviews
    r.editing=0; r.editor_open=false
}

begin_review_draft :: proc(a:^Editor,i:int)->bool {
    r:=&a.cleanup_review.reviews; d:=&a.review_draft
    memory_review_scan(a,memory_review_anchor(a,i))
    key:=r.keys[i]
    if review_draft_pending(a) {
        if !review_draft_matches(a,i) {
            a.status="Finish or discard the pending draft in Memory → Review and export first."
            return false
        }
    } else {
        d^={instances=len(r.candidates[key]),revision=review_revision(r.revisions[key])}
        copy(d.key[:],transmute([]u8)key)
        copy(d.anchor[:],transmute([]u8)r.anchors[i])
        if record,ok:=memory_disposition(a,i); ok { text_set(&d.original,record.reason) }
        d.reason=d.original
    }
    r.editing=i+1; r.editor_open=true
    return true
}

// Called after loading the new analysis's records, even if the directory
// disappeared. Rebuild indices from current evidence, never from a row number.
restore_review_draft :: proc(a:^Editor) {
    if !review_draft_pending(a) { return }
    d:=&a.review_draft; v:=&a.cleanup_review; r:=&v.reviews
    for _,i in v.overview.warnings {
        anchor:=memory_review_anchor(a,i)
        if anchor!=string(d.anchor[:]) { continue }
        memory_review_scan(a,anchor)
        matches:=r.candidates[string(d.key[:])]
        if len(matches)==0 || !review_draft_matches(a,matches[0]) { return }
        r.editing=matches[0]+1; r.editor_open=true
        if review_revision(r.revisions[r.keys[matches[0]]])!=d.revision { d.conflict=true }
        return
    }
}

copy_review_draft :: proc(a:^Editor) {
    if !review_draft_pending(a) { return }
    if a.review_draft.reason.length==0 { a.status="The review draft is empty."; return }
    editor:=&a.ui.editor
    if editor.set_clipboard!=nil && editor.set_clipboard(editor.clipboard_user_data,text_get(&a.review_draft.reason)) {
        a.status="Copied the Memory review draft."
    } else { a.status="Could not copy the Memory review draft." }
}

review_draft_controls :: proc(a:^Editor) {
    if !review_draft_pending(a) { return }
    ctx:=&a.ui; v:=&a.cleanup_review; r:=&v.reviews
    row(ctx); ui.heading(ctx,"Unsaved review draft")
    row(ctx,44); ui.text(ctx,text_get(&a.review_draft.reason) if a.review_draft.reason.length>0 else "(Reason cleared)")
    i:=r.editing-1
    if i>=0 && review_draft_matches(a,i) {
        row(ctx)
        if button(ctx,"Resume review") {
            memory_switch_list(v,memory_warning_section(v.overview.warnings[i].kind))
            list:=&v.lists[v.overview_section]; list.filter={}; list.restore_scroll=true; list.reveal=true
            memory_list_choose(v,Memory_List_Row{item=i},"")
            r.panel=false; r.editor_open=true
        }
    } else {
        row(ctx,44); ui.text(ctx,"No exact match in this analysis. Restore the original source and scope, or copy the draft.")
    }
    columns(ctx,2,25)
    if button(ctx,"Copy draft") { copy_review_draft(a) }
    if button(ctx,"Discard draft") { discard_review_draft(a); a.status="Discarded the Memory review draft." }
}
