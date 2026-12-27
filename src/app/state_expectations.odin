package main

import "core:mem"
import e "../engine"

// A contract edit only replaces this small review. Parameter proofs and
// open field searches continue borrowing the same immutable index.
state_read_review :: proc(b:^State_Build) {
    mem.dynamic_arena_free_all(&b.review_arena)
    context.allocator=mem.dynamic_arena_allocator(&b.review_arena)
    b.review=e.state_project_contracts(&b.index,&b.stop)
}

state_edit_expectation :: proc(a:^Editor,item:e.State_Expectation,enabled:bool) {
    b:=a.state_explorer.build
    if b==nil || b.worker!=nil || !state_build_current(a,b) || !b.index.ready {
        a.status="Refresh State Explorer before changing expectations."
        return
    }
    if a.protected_project || a.persistence.session_only {
        a.status="Read-only expectations require writable project metadata."
        return
    }
    if err:=e.save_state_expectation(a.root,a.persistence.owner,item,enabled); err!="" {
        set_status(a,"%s",err)
        return
    }
    state_read_review(b)
    for tab in a.tabs.items {
        p:=tab.state_page
        if p!=nil && p.review==&b.review {
            p.selected=-1
            state_filter_rows(p)
        }
    }
    if b.review.problem!="" { set_status(a,"%s",b.review.problem); return }
    a.status="Saved read-only expectation in .odviser/readonly.json" if enabled else "Removed saved read-only expectation."
}
