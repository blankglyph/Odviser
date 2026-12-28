package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import e "../engine"

// Only declaration identities cross a refresh. A usage offset is valid until
// the first resolution, and only against the exact displayed catalog bytes.
State_Key :: struct {
    file,owner,field:string,
    input:int `json:"input,omitempty"`, // one-based, field holds the parameter name
}
State_Request :: struct {
    file,global_name:string,
    contracts:bool,
    offset:int,
    parameter:e.State_Parameter_Key,
    example:int, // one-based row in the active field tab, never persisted
}
State_Build :: struct {
    catalog:^e.Catalog,
    configuration:u64,
    tests,dependencies:bool,
    worker:^thread.Thread,
    stop:bool,
    arena:mem.Dynamic_Arena,
    index:e.State_Index,
    review_arena:mem.Dynamic_Arena,
    review:e.State_Contract_Review,
    missing_collections:string,
    badge_entry:^e.Catalog_Entry,
    badges:[dynamic]^e.State_Parameter,
}
State_Explorer :: struct {
    build:^State_Build,
    builds,queries,explanations,badge_queries:int,
    input_tip:bool,
    menu:State_Request,
}
State_Page :: struct {
    key:State_Key,
    token:State_Request,
    error:string,
    paused:bool,
    contracts,issues_only:bool,
    review:^e.State_Contract_Review,
    arena:mem.Dynamic_Arena,
    result:e.State_Query_Result,
    inputs:State_Input_View,
    rows:[dynamic]State_Row,
    folded:map[^e.Catalog_Entry]bool,
    view:State_Result_View,
    view_selection:[State_Result_View]int,
    filters:State_Filters,
    selected:int,
    scroll:i32,
    reveal:bool,
    visible_procedures,visible_sites:int,
}

state_page :: proc(a:^Editor) -> ^State_Page {
    if a.tabs.active<0 || a.tabs.active>=len(a.tabs.items) { return nil }
    return a.tabs.items[a.tabs.active].state_page
}

new_state_page :: proc() -> ^State_Page {
    heap:=runtime.heap_allocator()
    p:=new(State_Page,heap)
    p.filters.local=true; p.filters.writes=true
    mem.dynamic_arena_init(&p.arena,heap,heap)
    return p
}

set_state_key :: proc(p:^State_Page,key:State_Key) {
    heap:=runtime.heap_allocator()
    next:=State_Key{strings.clone(key.file,heap),strings.clone(key.owner,heap),strings.clone(key.field,heap),key.input}
    delete(p.key.file,heap); delete(p.key.owner,heap); delete(p.key.field,heap)
    p.key=next
}

free_state_page :: proc(p:^State_Page) {
    if p==nil { return }
    mem.dynamic_arena_destroy(&p.arena)
    set_state_key(p,{})
    free(p,runtime.heap_allocator())
}

state_worker :: proc(t:^thread.Thread) {
    b:=(^State_Build)(t.data)
    context.allocator=mem.dynamic_arena_allocator(&b.arena)
    b.index=e.build_state_index(b.catalog,{include_tests=b.tests,include_dependencies=b.dependencies,stop=&b.stop})
    if !b.index.ready { b.review.problem=e.state_index_problem(&b.index); return }
    state_read_review(b)
    seen:map[string]bool
    for &d in b.catalog.entries {
        if d.kind!=.Import || !e.projection_entry_visible(b.catalog,&d,{include_tests=b.tests,include_dependencies=b.dependencies}) { continue }
        if sync.atomic_load(&b.stop) { return }
        name,sep,_:=strings.partition(d.signature,":")
        if sep=="" || name in seen || b.catalog.navigation.body_imports[{d.file,d.name}]!="" { continue }
        seen[name]=true
        b.missing_collections=name if b.missing_collections=="" else fmt.aprintf("%s, %s",b.missing_collections,name)
    }
}

state_build_current :: proc(a:^Editor,b:^State_Build) -> bool {
    return a.catalog!=nil && b.catalog==a.catalog && b.configuration==a.catalog.analysis_configuration &&
        b.tests==a.include_tests && b.dependencies==a.include_dependencies && !a.catalog.syntax_stale && !a.catalog.cancelled && !a.catalog.syntax_pending
}

// Scope changes and tab closure only signal a worker. Catalog teardown must
// join it before the index job and its syntax store can release borrowed data.
retire_state :: proc(a:^Editor,joining:bool) {
    b:=a.state_explorer.build
    if b==nil { return }
    sync.atomic_store(&b.stop,true)
    if b.worker!=nil {
        if !joining && !thread.is_done(b.worker) { return }
        thread.destroy(b.worker)
    }
    delete(b.badges)
    mem.dynamic_arena_destroy(&b.review_arena)
    mem.dynamic_arena_destroy(&b.arena)
    free(b,runtime.heap_allocator())
    a.state_explorer.build=nil
}

invalidate_state :: proc(a:^Editor,refresh:bool) {
    if refresh || state_page(a)!=nil {
        a.state_explorer.menu={}
        if a.tabs.request.kind==.State || a.tabs.request.kind==.StateSite { a.tabs.request={} }
    }
    for tab,i in a.tabs.items {
        p:=tab.state_page
        if p==nil { continue }
        // A preview and its Back/Forward history belong to the old query.
        // Retire them together even if this tab is currently parked.
        page:=&tab.content
        if i==a.tabs.active {
            page=&a.tab_content
            a.source_links.ready=false; a.source_links.hovered=false; a.source_memory={}
        }
        release_source_state(page)
        destroy_source_outline(&page.source_outline)
        page.source_location={}; page.source_view_selection={}; page.explorer_selected_path=""
        page.source_view_target_line=0; page.source_find.focus=false; page.source_find.dirty=true
        p.result={}; p.inputs={}; p.review=nil; p.rows=nil; p.folded=nil; p.scroll=0; p.selected=0
        p.view_selection={}
        // Pending token strings belong to this arena until resolution.
        if p.contracts || refresh || p.key.owner!="" { mem.dynamic_arena_free_all(&p.arena) }
        if p.contracts { p.error=""; continue }
        if refresh && p.key.owner=="" {
            p.token={}
            p.error="Source changed before selection completed. Select the field or global again."
        } else if p.key.owner!="" { p.error="" }
    }
    retire_state(a,refresh)
}

state_request :: proc(a:^Editor,source:State_Request) {
    a.tabs.request={kind=.State,state=source}
}

open_state_tab :: proc(a:^Editor,request:State_Request) {
    c:=a.catalog
    if c==nil { a.status="Wait for the source catalog and select the field again."; return }
    if request.contracts {
        new_editor_tab(a)
        tab:=a.tabs.items[a.tabs.active]
        tab.map_kind=.State; tab.state_page=new_state_page()
        tab.state_page.contracts=true
        a.definition_links_enabled=true
        a.status="State Explorer · Select a contract for evidence. Ctrl+Enter opens its source."
        service_state(a)
        return
    }
    if request.example>0 {
        // Resolve the row only after UI dispatch. A scope change discards
        // its generation and must never open a different, default example.
        p,b:=state_page(a),a.state_explorer.build
        if p==nil || b==nil || !state_build_current(a,b) || p.inputs.index!=&b.index ||
           p.view!=.Calls || request.example>len(p.inputs.callers.examples) { return }
        example:=p.inputs.callers.examples[request.example-1]
        open_state_input(a,example.hops[0].parameter.key,example)
        return
    }
    if request.parameter.entry!=nil && request.file=="" {
        // Graph rows are bound to the catalog, not a Source buffer.
        open_state_input(a,request.parameter)
        return
    }
    file:=c.navigation.files[request.file]
    message:=""
    text,first:=a.source_view_content.text,a.source_view_content.first_offset
    if type_root_view(a) { text=a.type_view.original; first=0 }
    if file==nil || !c.file_activity[file] && file in c.file_activity || editor_source_exclusion(a,request.file)!=.None ||
       !a.include_tests && e.source_is_test(request.file,c.root,c.test_scope) {
        message="This file is outside the active State scope. Check the build target and Explorer filters."
    } else if first<0 || first+len(text)>len(file.src) || file.src[first:first+len(text)]!=text {
        message="Displayed source differs from the index. Refresh and select the field or global again."
    }
    if message=="" && request.parameter.entry!=nil {
        open_state_input(a,request.parameter)
        return
    }
    new_editor_tab(a)
    tab:=a.tabs.items[a.tabs.active]
    tab.map_kind=.State
    p:=new_state_page(); tab.state_page=p
    p.error=message
    if message=="" {
        // Copy menu strings, which can belong to the previous tab's outline.
        allocator:=mem.dynamic_arena_allocator(&p.arena)
        p.token={file=strings.clone(request.file,allocator),global_name=strings.clone(request.global_name,allocator),offset=request.offset}
    }
    a.definition_links_enabled=true
    a.status="State Explorer · Select a site to preview it. Ctrl+click opens a Source tab."
    service_state(a)
}

// Limit rebinding to the saved declaration file, then require an unambiguous
// owner in the active package. Never select a promoted substitute after edits.
state_resolve_page :: proc(a:^Editor,p:^State_Page,b:^State_Build) {
    if p.contracts {
        p.inputs.index=&b.index
        p.review=&b.review
        p.result={status=.Ready,scope=b.index.scope,project_incomplete=e.state_contract_source_errors(&b.index)}
        a.state_explorer.queries+=1
        state_filter_rows(p)
        return
    }
    if p.key.input!=0 { state_resolve_input(a,p,b); return }
    idx:=&b.index
    c:=b.catalog
    context.allocator=mem.dynamic_arena_allocator(&p.arena)
    selection:e.State_Selection
    rebind:=p.key.owner!=""
    if rebind || p.token.global_name!="" {
        file,name:=p.token.file,p.token.global_name
        if rebind { file=e.resolve_path(c.root,p.key.file); name=p.key.owner }
        owner:^e.Catalog_Entry
        excluded:=false
        for d in c.navigation.file_entries[c.navigation.files[file]] {
            if d.name!=name || d.kind!=(e.Catalog_Kind.Global if p.key.field=="" else e.Catalog_Kind.Type) { continue }
            if idx.owners[d]==.Excluded { excluded=true; continue }
            if owner!=nil || idx.owners[d]==.Ambiguous { p.error="Ambiguous declaration. Select a unique field or global again."; return }
            owner=d
        }
        if owner==nil {
            p.error="Declaration is outside the active State scope." if excluded else "Declaration no longer found. Select a field or global again."
            return
        }
        selection=e.State_Target{owner,p.key.field}
    } else { selection=e.State_Token{p.token.file,p.token.offset} }
    q:=e.state_query(idx,selection)
    a.state_explorer.queries+=1
    if q.status!=.Ready {
        #partial switch q.status {
        case .Ambiguous: p.error="Ambiguous selection. Choose a unique field or global declaration."
        case .Excluded: p.error="Declaration is outside the active State scope."
        case: p.error="No matching declaration. Select a struct field, global or resolved usage again."
        }
        return
    }
    d:=q.target.owner
    key:=State_Key{e.projection_file_identity(c.root,d.source.file),d.name,q.target.field,0}
    if rebind && key!=p.key { p.error="The field declaration changed. Select it again."; return }
    if !rebind { set_state_key(p,key) }
    p.token={}
    p.result=q
    p.inputs.index=idx
    state_filter_rows(p)
}

// Called before drawing. A parked result is rebuilt lazily on activation.
service_state :: proc(a:^Editor) {
    v:=&a.state_explorer
    if b:=v.build; b!=nil {
        if !sync.atomic_load(&b.stop) && !state_build_current(a,b) { invalidate_state(a,b.catalog!=a.catalog) }
        if v.build!=nil && sync.atomic_load(&v.build.stop) {
            retire_state(a,false)
            if v.build!=nil { return }
        }
    }
    // Finish even if the requesting tab has been parked. Visual Code can
    // then display the shared result without starting another request.
    if b:=v.build; b!=nil && b.worker!=nil {
        if !thread.is_done(b.worker) { return }
        thread.destroy(b.worker); b.worker=nil
        if b.review.problem!="" { set_status(a,"%s",b.review.problem) }
        else if issues:=len(b.review.contracts)-b.review.counts[.Verified]; issues>0 {
            set_status(a,"Read-only contracts · %d need review · %d violated",issues,b.review.counts[.Violated])
        }
    }
    p:=state_page(a)
    if p==nil || p.paused || p.error!="" || p.result.status==.Ready { return }
    if a.catalog==nil || a.catalog.syntax_stale || a.catalog.cancelled || !request_project_syntax(a) { return }
    b:=v.build
    if b==nil {
        heap:=runtime.heap_allocator()
        b=new(State_Build,heap)
        b.catalog=a.catalog; b.configuration=a.catalog.analysis_configuration
        b.tests=a.include_tests; b.dependencies=a.include_dependencies
        mem.dynamic_arena_init(&b.arena,heap,heap)
        mem.dynamic_arena_init(&b.review_arena,heap,heap)
        b.worker=thread.create(state_worker,name="State Explorer")
        b.worker.data=b
        v.build=b; v.builds+=1
        thread.start(b.worker)
        return
    }
    if !b.index.ready {
        p.error=strings.clone(b.review.problem,mem.dynamic_arena_allocator(&p.arena))
        return
    }
    state_resolve_page(a,p,b)
}
