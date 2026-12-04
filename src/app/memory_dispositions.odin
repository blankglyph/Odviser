package main

import "base:runtime"
import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

// Store one complete decision per evidence fingerprint. Independent findings
// can be reviewed by separate editor instances without rewriting a shared list.
Memory_Disposition :: struct {
    version:int,
    source_root,anchor,fingerprint,reason,title,file,procedure:string,
    original_line,instances:int,
    intentional:bool,
    revision:string `json:",omitempty"`,
}
Memory_Decl_Tokens :: struct { digest:string, offsets:[dynamic]int }
Memory_Reviews :: struct {
    loaded,panel,history,editor_open:bool,
    load_error:string,
    records:map[string]Memory_Disposition,
    // Digest of the exact bytes read, including reopened decisions. A missing
    // key means this editor observed no record for the finding.
    revisions:map[string][64]u8,
    tokens:map[int]Memory_Decl_Tokens, enclosing:map[int]int,
    anchors,keys:map[int]string,
    candidates:map[string][dynamic]int,
    scanned:map[string]bool,
    editing:int, // one-based warning index for the review draft
    scope:Memory_Report_Scope,
}
memory_digest :: proc(s:string)->string {
    state:sha2.Context_256; sha2.init_256(&state); sha2.update(&state,transmute([]u8)s)
    digest:[32]u8; sha2.final(&state,digest[:]); return string(hex.encode(digest[:]))
}
memory_output_path :: proc(a:^Editor,leaf:string)->(string,string) {
    if a.protected_project || a.root=="" { return "","No configured Odviser workspace." }
    if err:=e.validate_project_metadata(a.root); err!="" { return "",err }
    path:=e.join_path(e.metadata_dir(a.root),leaf)
    if err:=e.validate_plain_path(path); err!="" { return "",err }
    return path,""
}
memory_review_directory :: proc(a:^Editor)->(string,string) {
    return memory_output_path(a,"memory-reviews")
}
// The containing .odviser directory scopes each decision. Keep disk names
// short for Windows and verify the complete fingerprint before replacement.
memory_review_name :: proc(key:string)->string {
    return fmt.aprintf("v2-%s.json",key[:32])
}
memory_hex_digest :: proc(value:string)->bool {
    if len(value)!=64 { return false }
    for c in value { if !(c>='0' && c<='9' || c>='a' && c<='f') { return false } }
    return true
}
valid_memory_review :: proc(record:Memory_Disposition,name:string)->bool {
    if !memory_hex_digest(record.fingerprint) || !memory_hex_digest(record.anchor) ||
       record.instances<=0 || strings.trim_space(record.reason)=="" { return false }
    return record.version==2 && record.source_root=="." && name==memory_review_name(record.fingerprint) &&
           (record.revision=="" || memory_hex_digest(record.revision))
}

// Display paths can contain ../ for external dependencies. Their identity
// must stay tied to the dependency even when the project moves deeper.
memory_review_file :: proc(a:^Editor,entry:int)->string {
    file:=memory_list_place(a,entry).file
    if strings.has_prefix(file,"../") || os.is_absolute_path(file) {
        return e.canonical_path(a.catalog.entries[entry].source.file)
    }
    return file
}
memory_review_parent :: proc(a:^Editor,i:int)->int {
    r:=&a.cleanup_review.reviews; d:=&a.catalog.entries[i]
    if !d.nested_literal { return i }
    if parent,ok:=r.enclosing[i]; ok { return parent }
    context.allocator=memory_scope_allocator(&a.cleanup_review)
    for &candidate,j in a.catalog.entries {
        if !candidate.nested_literal && candidate.file==d.file && candidate.source.offset<=d.source.offset &&
           candidate.source.end_offset>=d.source.end_offset { r.enclosing[i]=j; return j }
    }
    return i
}
memory_report_target :: proc(a:^Editor)->string {
    if a.catalog.build_target!="" { return a.catalog.build_target }
    return strings.to_lower(fmt.tprintf("%v_%v",ODIN_OS,ODIN_ARCH),context.temp_allocator)
}
memory_review_anchor :: proc(a:^Editor,i:int)->string {
    v:=&a.cleanup_review; r:=&v.reviews
    if key,ok:=r.anchors[i]; ok { return key }
    context.allocator=memory_scope_allocator(v)
    w:=v.overview.warnings[i]; d:=a.catalog.entries[memory_review_parent(a,w.site.entry)]
    file:=memory_review_file(a,w.site.entry)
    key:=memory_digest(fmt.tprintf("%s\x00%s\x00%s\x00%v",file,d.package_name,d.name,w.kind))
    r.anchors[i]=key; return key
}
// Positions are token ordinals within the declaration. The digest includes
// literals and Odin's inserted semicolons, and ignores comment tokens.
memory_review_decl :: proc(a:^Editor,i:int)->Memory_Decl_Tokens {
    v:=&a.cleanup_review
    if result,ok:=v.reviews.tokens[i]; ok { return result }
    context.allocator=memory_scope_allocator(v)
    entry:=&a.catalog.entries[i]; result:=Memory_Decl_Tokens{}
    b:=strings.builder_make(context.temp_allocator)
    if entry.file!=nil {
        lo:=clamp(entry.source.offset,0,len(entry.file.src))
        hi:=clamp(entry.source.end_offset,lo,len(entry.file.src))
        lexer:tokenizer.Tokenizer; tokenizer.init(&lexer,entry.file.src[lo:hi],"",nil)
        for {
            t:=tokenizer.scan(&lexer); if t.kind==.EOF { break }
            if t.kind==.Comment { continue }
            fmt.sbprintf(&b,"%d/%d:",int(t.kind),len(t.text)); strings.write_string(&b,t.text)
            append(&result.offsets,lo+t.pos.offset)
        }
    }
    result.digest=memory_digest(strings.to_string(b)); v.reviews.tokens[i]=result
    return result
}
memory_review_site :: proc(a:^Editor,b:^strings.Builder,s:e.Cleanup_Site) {
    if s.source.file=="" { strings.write_string(b,"-\x00"); return }
    parent:=memory_review_parent(a,s.entry); entry:=&a.catalog.entries[parent]; decl:=memory_review_decl(a,parent)
    first,last:=0,len(decl.offsets)
    for first<last { mid:=(first+last)/2; if decl.offsets[mid]<s.source.offset { first=mid+1 } else { last=mid } }
    fmt.sbprintf(b,"%s\x00%s\x00%s\x00%s\x00%d\x00%s\x00%v\x00%s\x00%s\x00",memory_review_file(a,s.entry),
                 entry.package_name,entry.name,decl.digest,first,"procedure literal" if strings.contains(s.label,"proc@") else s.label,s.deferred,
                 e.memory_field_guard(&a.cleanup_review.index,a.catalog,s),e.memory_iteration_title(&a.cleanup_review.index,s))
}
memory_review_path :: proc(a:^Editor,b:^strings.Builder,p:e.Memory_Evidence) {
    v:=&a.cleanup_review; idx:=&v.index
    fmt.sbprintf(b,"path/%v/%v/%v\x00",p.fate,p.stop,p.possible)
    if p.allocation>=0 {
        memory_review_site(a,b,idx.allocations[p.allocation].site)
        fmt.sbprintf(b,"ordering limited/%v\x00",v.overview.allocations[p.allocation].order_limited)
    }
    if p.allocator>=0 {
        g:=v.overview.allocators[p.allocator]
        fmt.sbprintf(b,"%v/%v\x00",g.kind,g.caps)
        // A worker temp label contains its launch line. The launch site itself
        // supplies the durable identity. Ambient domains have only their name.
        if g.has_site { memory_review_site(a,b,g.site) } else { fmt.sbprintf(b,"%s\x00",g.label) }
    }
    if p.call!=0 { memory_review_site(a,b,idx.call_sites[p.call]) }
    if outcome,ok:=report_outcome(v,p.selection); ok {
        fmt.sbprintf(b,"result/%s/%v\x00",outcome.result,outcome.limited)
        for frame:=outcome.path; frame!=nil; frame=frame.outer { memory_review_site(a,b,idx.call_sites[frame.call]) }
        if outcome.replacement>0 { memory_review_site(a,b,idx.loop_replacements[outcome.replacement-1].site) }
        if outcome.boundary>0 {
            boundary:=idx.boundaries[outcome.boundary-1]
            fmt.sbprintf(b,"%v/%s/%s\x00",boundary.kind,boundary.api,boundary.explanation)
            memory_review_site(a,b,boundary.site)
        }
    }
    if p.ownership>0 {
        own:=idx.ownership[p.ownership-1]; fmt.sbprintf(b,"%s/%s/%v/%v/%v/%v",own.field,own.flag,own.state,own.limited,own.guarded_release,own.release_disabled)
    }
    for step in p.steps {
        fmt.sbprintf(b,"%v\x00",step.kind); memory_review_site(a,b,step.site)
        if step.call!=0 { memory_review_site(a,b,idx.call_sites[step.call]) }
    }
}
memory_review_key :: proc(a:^Editor,i:int)->string {
    v:=&a.cleanup_review; r:=&v.reviews; idx:=&v.index
    if key,ok:=r.keys[i]; ok { return key }
    context.allocator=memory_scope_allocator(v)
    w:=v.overview.warnings[i]; p:=memory_selected_path(v,{true,{.Warning,i,0}})
    b:=strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&b,"1\x00%s\x00%s\x00%v\x00",memory_review_anchor(a,i),memory_report_target(a),a.include_tests)
    for d in a.catalog.build_defines { fmt.sbprintf(&b,"%d:%s",len(d),d) }
    fmt.sbprintf(&b,"\x00%v/%v/%v/%v/%v/%v/%v/%v/%v\x00",w.kind,w.possible,w.prior_iteration,w.backing_access,w.backing_move,p.fate,p.stop,p.possible,memory_finding_level(&v.overview,w))
    memory_review_site(a,&b,w.site)
    if w.has_related { memory_review_site(a,&b,w.related) }
    if w.kind==.Use_After_Free || w.kind==.Double_Free {
        site:=w.site; site.guard=w.condition
        fmt.sbprintf(&b,"condition/%v/%v/%v/%s\x00",w.condition==e.GUARD_TRUE,w.condition==e.GUARD_FALSE,
                     w.condition==e.GUARD_UNKNOWN,e.memory_field_guard(idx,a.catalog,site))
    }
    memory_review_path(a,&b,p)
    if w.kind==.Allocator_Mismatch { fmt.sbprintf(&b,"%v\x00",memory_warning_route(&v.overview,w)) }
    if w.kind==.No_Release || w.kind==.Temp_Escape {
        owner:=v.overview.owners[w.owner]; fmt.sbprintf(&b,"%s/%v\x00",owner.label,owner.status)
    }
    if w.kind==.No_Release {
        owner:=v.overview.owners[w.owner]
        stores:=make([dynamic]string,context.temp_allocator)
        for si in owner.unreleased_stores {
            signature:=strings.builder_make(context.temp_allocator)
            memory_review_site(a,&signature,idx.stores[si].site)
            memory_review_path(a,&signature,memory_selected_path(v,{true,{.Store,si,-1}}))
            append(&stores,memory_digest(strings.to_string(signature)))
        }
        slice.sort(stores[:]); for digest in stores { strings.write_string(&b,digest) }
    }
    if w.borrow_row>0 {
        x:=v.overview.borrows[w.borrow_row-1]; fmt.sbprintf(&b,"%v/%v/%v",x.state,x.limited,x.uncertain_offset)
        memory_review_site(a,&b,x.owner)
    }
    if w.kind==.Async_Lifetime {
        x:=v.overview.async_lifetimes[w.async_row]; fmt.sbprintf(&b,"%v/%s/%s/%d/%v",x.state,x.subject,x.member,x.argument,x.limited)
    }
    if w.kind==.Boundary_Cleanup {
        x:=idx.boundaries[w.boundary]; fmt.sbprintf(&b,"%v/%s/%s",x.kind,x.api,x.explanation)
    }
    key:=memory_digest(strings.to_string(b)); r.keys[i]=key; return key
}
memory_review_scan :: proc(a:^Editor,anchor:string) {
    v:=&a.cleanup_review; r:=&v.reviews
    if r.scanned[anchor] { return }
    context.allocator=memory_scope_allocator(v)
    r.scanned[anchor]=true
    for _,i in v.overview.warnings {
        if memory_review_anchor(a,i)!=anchor { continue }
        key:=memory_review_key(a,i); group:=r.candidates[key]
        append(&group,i); r.candidates[key]=group
    }
}
read_memory_review :: proc(dir,name:string)->(record:Memory_Disposition,digest,err:string) {
    path:=e.join_path(dir,name)
    if e.validate_plain_path(path)!="" { return {},"","A saved review has an unsafe path." }
    bytes,read_err:=os.read_entire_file(path,context.temp_allocator)
    if read_err==.Not_Exist { return {},"","" }
    if read_err!=nil || json.unmarshal(bytes,&record)!=nil || !valid_memory_review(record,name) {
        return {},"","A saved review is unreadable or has an unsupported version."
    }
    return record,memory_digest(string(bytes)),""
}

// Keys and anchors live for the analysis scope. Only these four display
// strings are replaceable. Reports snapshot them before the next edit.
copy_review_text :: proc(record:Memory_Disposition,allocator:=context.allocator)->Memory_Disposition {
    result:=record
    result.reason=strings.clone(record.reason,allocator)
    result.title=strings.clone(record.title,allocator)
    result.file=strings.clone(record.file,allocator)
    result.procedure=strings.clone(record.procedure,allocator)
    return result
}

release_review_text :: proc(record:Memory_Disposition) {
    heap:=runtime.heap_allocator()
    delete(record.reason,heap); delete(record.title,heap)
    delete(record.file,heap); delete(record.procedure,heap)
}

clear_memory_reviews :: proc(r:^Memory_Reviews) {
    for _,record in r.records { release_review_text(record) }
    r^={}
}

remember_memory_review :: proc(v:^Cleanup_Review_View,key,anchor:string,record:Memory_Disposition,digest:string) {
    context.allocator=memory_scope_allocator(v)
    r:=&v.reviews
    r.revisions[key]=review_revision(digest)
    previous,exists:=r.records[key]
    if record.intentional {
        // No references to decoded JSON, the draft buffer or the disk nonce.
        visible:=record
        visible.source_root="."; visible.fingerprint=key; visible.anchor=anchor; visible.revision=""
        if exists && previous==visible { return }
        // Copy before release, even when the input borrows the old reason.
        r.records[key]=copy_review_text(visible,runtime.heap_allocator())
    } else if exists { delete_key(&r.records,key) }
    if exists { release_review_text(previous) }
}

memory_reviews_load :: proc(a:^Editor) {
    v:=&a.cleanup_review; r:=&v.reviews
    if r.loaded || a.root=="" { return }
    context.allocator=context.temp_allocator
    r.loaded=true
    defer restore_review_draft(a)
    dir,err:=memory_review_directory(a)
    if err!="" { r.load_error=strings.clone(err,memory_scope_allocator(v)); return }
    if !os.exists(dir) { return }
    files,io_err:=os.read_directory_by_path(dir,-1,context.temp_allocator)
    if io_err!=nil { r.load_error="Could not read saved memory reviews."; return }
    for file in files {
        if !strings.has_prefix(file.name,"v2-") || !strings.has_suffix(file.name,".json") { continue }
        record,digest,failure:=read_memory_review(dir,file.name)
        if failure!="" { r.load_error=failure; continue }
        if digest!="" {
            allocator:=memory_scope_allocator(v)
            key:=strings.clone(record.fingerprint,allocator)
            anchor:=strings.clone(record.anchor,allocator) if record.intentional else ""
            remember_memory_review(v,key,anchor,record,digest)
        }
    }
    for _,record in r.records { memory_review_scan(a,record.anchor) }
}
memory_review_current :: proc(r:^Memory_Reviews,record:Memory_Disposition)->bool {
    matches:=r.candidates[record.fingerprint]
    return len(matches)>0 && len(matches)==record.instances && r.anchors[matches[0]]==record.anchor
}
memory_disposition :: proc(a:^Editor,i:int)->(Memory_Disposition,bool) {
    r:=&a.cleanup_review.reviews; key:=r.keys[i]; record,ok:=r.records[key]
    return record,ok && memory_review_current(r,record)
}
refresh_review_rows :: proc(a:^Editor) {
    v:=&a.cleanup_review
    for section in ([2]Overview_Section{.Warnings,.Notes}) {
        list:=&v.lists[section]
        for &row in list.rows { _,row.intentional=memory_disposition(a,row.item) }
        list.filtered=false
    }
}

reload_memory_review :: proc(a:^Editor,i:int)->bool {
    v:=&a.cleanup_review; r:=&v.reviews
    context.allocator=context.temp_allocator
    dir,err:=memory_review_directory(a); if err!="" { set_status(a,"%s",err); return false }
    anchor:=memory_review_anchor(a,i); memory_review_scan(a,anchor); key:=memory_review_key(a,i)
    saved,digest,failure:=read_memory_review(dir,memory_review_name(key))
    if failure!="" { a.status=failure; return false }
    if digest!="" && (saved.fingerprint!=key || saved.anchor!=anchor) {
        a.status="The saved review belongs to a different finding."; return false
    }
    remember_memory_review(v,key,anchor,saved,digest)
    refresh_review_rows(a)
    if review_draft_matches(a,i) {
        d:=&a.review_draft
        d.revision=review_revision(digest); d.conflict=false
        d.original={}
        if saved.intentional { text_set(&d.original,saved.reason) }
    }
    a.status="Loaded the latest review. Your draft was kept."
    if digest=="" { a.status="The review was deleted. Your draft was kept." }
    else if !saved.intentional { a.status="The finding was reopened. Your draft was kept." }
    return true
}

// POSIX record locks are process-wide. Serialize local opens through close
// as well, so a second thread cannot release the first writer's file lock.
review_write_mutex:sync.Mutex

memory_save_disposition :: proc(a:^Editor,i:int,reason:string,intentional:bool)->bool {
    v:=&a.cleanup_review; r:=&v.reviews
    if i<0 || i>=len(v.overview.warnings) { return false }
    memory_reviews_load(a)
    reason:=strings.trim_space(reason)
    if reason=="" { a.status="Enter a reason for this review."; return false }
    context.allocator=context.temp_allocator
    dir,err:=memory_review_directory(a); if err!="" { set_status(a,"%s",err); return false }
    anchor:=memory_review_anchor(a,i); memory_review_scan(a,anchor); key:=memory_review_key(a,i)
    w:=v.overview.warnings[i]; decl:=&a.catalog.entries[w.site.entry]
    d:=&a.review_draft
    if review_draft_pending(a) {
        if !review_draft_matches(a,i) {
            a.status="The pending draft does not match this finding. Copy or discard it in Review and export."
            return false
        }
        if d.conflict || d.revision!=r.revisions[key] {
            d.conflict=true
            a.status="Review changed on disk. Reload the latest review before retrying. Your draft was kept."
            return false
        }
        if !intentional { a.status="Submit or discard your edited reason before reopening the finding."; return false }
    }
    if !intentional {
        if _,accepted:=memory_disposition(a,i); !accepted { a.status="No current intentional finding to reopen."; return false }
    }
    // A new token distinguishes a change followed by a return to the same
    // reason. Hashing the complete document also detects edits outside Odviser.
    nonce:[32]u8; crypto.rand_bytes(nonce[:])
    record:=Memory_Disposition{2,".",anchor,key,reason,memory_warning_title(&v.overview,w),
                              memory_review_file(a,w.site.entry),decl.name,w.site.source.line,len(r.candidates[key]),intentional,string(hex.encode(nonce[:]))}
    data,jerr:=json.marshal(record,{pretty=true}); if jerr!=nil { a.status="Could not encode the review."; return false }
    name:=memory_review_name(key)
    path:=e.join_path(dir,name)
    {
        sync.mutex_lock(&review_write_mutex); defer sync.mutex_unlock(&review_write_mutex)
        // The lock must outlive atomic replacement of the JSON file.
        lock_path:=e.join_path(dir,"reviews.lock")
        lock,lock_err:=e.open_metadata_lock(lock_path,a.persistence.owner)
        if lock_err!="" { set_status(a,"%s",lock_err); return false }
        defer os.close(lock)
        if !e.lock_metadata_file(lock) { a.status="Cannot lock saved reviews."; return false }
        saved,digest,failure:=read_memory_review(dir,name)
        if failure!="" { a.status=failure; return false }
        if digest!="" && (saved.fingerprint!=key || saved.anchor!=anchor) {
            a.status="The saved review belongs to a different finding."; return false
        }
        if review_revision(digest)!=r.revisions[key] {
            if !review_draft_pending(a) {
                _=begin_review_draft(a,i)
                if intentional { text_set(&d.reason,reason) }
            }
            d.conflict=true
            a.status="Review changed on disk. Reload the latest review before retrying. Your draft was kept."
            return false
        }
        if publish_err:=e.write_metadata_file(path,data,require_new=digest=="",owner=a.persistence.owner); publish_err!="" {
            set_status(a,"%s",publish_err); return false
        }
    }
    remember_memory_review(v,key,anchor,record,memory_digest(string(data)))
    refresh_review_rows(a)
    discard_review_draft(a)
    a.status="Saved intentional finding." if intentional else "Reopened finding."
    return true
}
memory_review_editor :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; r:=&v.reviews; i:=v.item
    memory_reviews_load(a)
    record,accepted:=memory_disposition(a,i)
    if accepted { row(ctx,44); ui.text(ctx,fmt.tprintf("Intentional · %s",record.reason)) }
    open:=r.editor_open && r.editing==i+1
    row(ctx)
    rect:=ui.layout_next(ctx)
    id:=ui.get_id(ctx,"Review finding")
    if ui.button_pressed(ctx,id,rect) {
        if open { r.editor_open=false; open=false }
        else { open=begin_review_draft(a,i) }
    }
    ui.draw_control_frame(ctx,id,rect,.BUTTON)
    ui.draw_control_text(ctx,"Close review" if open else "Review finding",rect,.TEXT,{.ALIGN_CENTER})
    if !open { return }
    d:=&a.review_draft
    ui.push_id(ctx,r.keys[i]); defer ui.pop_id(ctx)
    row(ctx); _=ui.textbox_raw(ctx,d.reason.bytes[:],&d.reason.length,ui.get_id(ctx,"Review reason"),ui.layout_next(ctx),"Reason for accepting this finding")
    if d.conflict {
        row(ctx); ui.text(ctx,"Review changed on disk. Your draft is still here.")
        row(ctx); if button(ctx,"Reload latest review and keep draft") { _=reload_memory_review(a,i) }
    } else {
        count:=len(r.candidates[r.keys[i]])
        row(ctx)
        if button(ctx,fmt.tprintf("Mark %d equivalent findings intentional",count) if count>1 else "Mark intentional") {
            _=memory_save_disposition(a,i,text_get(&d.reason),true)
            return
        }
        if accepted && !review_draft_pending(a) {
            row(ctx); if button(ctx,"Reopen finding") { _=memory_save_disposition(a,i,record.reason,false) }
        }
    }
    if review_draft_pending(a) {
        row(ctx); if button(ctx,"Discard draft") { discard_review_draft(a); a.status="Discarded the Memory review draft." }
    }
}
memory_review_history :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; r:=&v.reviews
    ids:=make([dynamic]string,context.temp_allocator)
    for id in r.records { append(&ids,id) }
    slice.sort(ids[:])
    if len(ids)==0 { row(ctx); ui.text(ctx,"No intentional findings have been saved.") }
    for id in ids {
        record:=r.records[id]; matches:=r.candidates[id]
        current:=memory_review_current(r,record)
        ui.push_id(ctx,id); defer ui.pop_id(ctx)
        row(ctx); ui.heading(ctx,record.title)
        row(ctx,44); ui.text(ctx,fmt.tprintf("%s · %s:%d · %s",record.procedure,record.file,record.original_line,record.reason))
        if !current { row(ctx); ui.text(ctx,"Previous review · no exact current match"); continue }
        row(ctx); if button(ctx,"Inspect intentional finding") {
            i:=matches[0]; section:=memory_warning_section(v.overview.warnings[i].kind)
            memory_switch_list(v,section); list:=&v.lists[section]; list.filter={}; list.restore_scroll=true; list.reveal=true
            memory_list_choose(v,Memory_List_Row{item=i},""); r.panel=false
        }
    }
}
