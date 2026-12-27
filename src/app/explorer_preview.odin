package main

import "base:runtime"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import e "../engine"

// The preview owns no catalog pointers. Read just the requested directories,
// even while the index is loading its cache or retiring an earlier worker.
// A filename search also requests unopened folders in bounded batches.
Explorer_Preview :: struct {
    worker:^thread.Thread,
    arena:mem.Dynamic_Arena,
    owner:e.Project_Root,
    stop:bool,
    requests:[dynamic]Explorer_Directory,
    search_cursor:int,
    checked_rows:u64,
    include_tests,scope_pending:bool,
}

Explorer_Directory :: struct {
    index:int,
    path:string,
    children:[dynamic]Catalog_Tree_Row,
    failed:bool,
}

read_explorer_directory :: proc(p:^Explorer_Preview,d:^Explorer_Directory) {
    d.failed=true
    if e.validate_plain_path(d.path)!="" { return }
    dir,err:=os.open(d.path)
    if err!=nil { return }
    defer os.close(dir)
    it:=os.read_directory_iterator_create(dir); defer os.read_directory_iterator_destroy(&it)
    for item in os.read_directory_iterator(&it) {
        if sync.atomic_load(&p.stop) { return }
        name:=item.name
        folder:=item.type==.Directory
        if folder {
            if name=="." || name==".." || e.catalog_skip_directory(name) { continue }
        } else if item.type!=.Regular || !(strings.has_suffix(name,".odin") || c_source_path(name) ||
                   e.asm_source_path(name) || e.ld_source_path(name) || e.markdown_path(name)) { continue }
        path:=e.join_path(d.path,name)
        when ODIN_OS==.Windows { if e.validate_plain_path(path)!="" { continue } }
        row:=Catalog_Tree_Row{label=filepath.base(path),entry_index= -1}
        if folder { row.kind=.Directory; row.directory=path }
        else { row.kind=.File; row.source_file=path }
        row.key=catalog_tree_path_key(row.kind,path)
        append(&d.children,row)
    }
    _,failure:=os.read_directory_iterator_error(&it)
    d.failed=failure!=nil
}

explorer_preview_worker :: proc(t:^thread.Thread) {
    p:=(^Explorer_Preview)(t.data)
    context.allocator=mem.dynamic_arena_allocator(&p.arena)
    // Path keys use the temporary allocator. Keep them through the UI handoff.
    context.temp_allocator=context.allocator
    if p.owner.handle!={} && !e.project_root_current(p.owner) {
        for &d in p.requests { d.failed=true }
        return
    }
    for &d in p.requests {
        if sync.atomic_load(&p.stop) { return }
        read_explorer_directory(p,&d)
    }
}

release_explorer_batch :: proc(p:^Explorer_Preview) {
    if p.worker==nil { return }
    sync.atomic_store(&p.stop,true)
    thread.destroy(p.worker)
    mem.dynamic_arena_destroy(&p.arena)
    p.worker=nil; p.requests=nil
}

explorer_preview_add :: proc(a:^Editor,cache:^Catalog_Tree_Cache,parent:int,row:Catalog_Tree_Row,ignore:^e.Git_Ignore=nil) {
    allocator:=mem.dynamic_arena_allocator(&cache.arena)
    context.allocator=allocator
    path:=catalog_tree_item_path(row)
    dir:=row.kind==.Directory
    item:=row
    item.key=strings.clone(row.key)
    owned:=strings.clone(path)
    if dir { item.directory=owned } else { item.source_file=owned }
    item.label=filepath.base(owned)
    default_open:=parent<0 || parent==0 && strings.equal_fold(item.label,"src")
    index:=catalog_tree_add_node(&cache.nodes,&cache.paths,parent,item,default_open)
    node:=&cache.nodes[index]
    node.sort_label=strings.clone(node.sort_label)
    node.preview_pending=dir
    explorer_preview_scope(a,cache,index,ignore)
    if !dir {
        if e.asm_source_path(path) { node.foreign_file.language=.ASM }
        else if e.ld_source_path(path) { node.foreign_file.language=.LD }
        else if c_source_path(path) { node.foreign_file.language=.C }
    }
}

// Parents precede children. Keep loaded branches across scope changes, but
// never display or request anything below an excluded or hidden directory.
explorer_preview_scope :: proc(a:^Editor,cache:^Catalog_Tree_Cache,index:int,ignore:^e.Git_Ignore) {
    context.allocator=context.temp_allocator
    node:=&cache.nodes[index]
    if node.parent>=0 {
        parent:=&cache.nodes[node.parent]
        if !parent.physical || parent.row.exclusion!=.None || e.git_ignored(ignore,catalog_tree_item_path(node.row)) {
            node.physical=false; node.row.exclusion=.Parent
            return
        }
    }
    dir:=node.row.kind==.Directory
    path:=catalog_tree_item_path(node.row)
    node.row.exclusion=editor_source_exclusion(a,path,dir)
    node.physical=a.include_tests || node.parent<0 || node.row.exclusion==.Path || !e.source_is_test(path,a.root,{},dir)
}

update_explorer_preview_scope :: proc(a:^Editor) {
    cache:=&a.catalog_tree_cache
    if !cache.hierarchy_valid || cache.catalog!=nil { return }
    ignore:=e.job_git_ignore(a.index_job)
    cache.preview.scope_pending=ignore==nil
    if ignore==nil { return }
    for _,i in cache.nodes { explorer_preview_scope(a,cache,i,ignore) }
    cache.preview.search_cursor=0
    cache.projection_valid=false
    catalog_tree_mark_reveal(cache,cache.reveal_node,false)
    cache.reveal_node= -1
}

explorer_preview_update :: proc(a:^Editor,cache:^Catalog_Tree_Cache,filtering:bool) {
    p:=&cache.preview
    if !cache.hierarchy_valid {
        invalidate_catalog_tree_cache(cache)
        p.include_tests=a.include_tests
        allocator:=mem.dynamic_arena_allocator(&cache.arena)
        cache.paths=make(map[string]int,allocator)
        cache.nodes=make([dynamic]Catalog_Tree_Node,allocator)
        cache.project_index=0; cache.dependencies_index= -1
        explorer_preview_add(a,cache,-1,{kind=.Directory,key=catalog_tree_path_key(.Directory,a.root),directory=a.root,entry_index= -1})
        cache.hierarchy_valid=true
    }
    // Only borrow the worker's immutable Git snapshot for this frame. A
    // scope edit can retire that worker while a directory read is in flight.
    ignore:=e.job_git_ignore(a.index_job)
    if p.include_tests!=a.include_tests || p.scope_pending && ignore!=nil {
        p.include_tests=a.include_tests
        update_explorer_preview_scope(a)
    }
    signature:=catalog_tree_filter_signature(a)
    first:=len(cache.nodes)
    if ignore!=nil && p.worker!=nil && thread.is_done(p.worker) {
        thread.join(p.worker)
        for &d in p.requests {
            if cache.nodes[d.index].row.exclusion!=.None { continue }
            cache.nodes[d.index].preview_pending=false
            if d.failed { set_status(a,"Cannot list %s",d.path) }
            for item in d.children { explorer_preview_add(a,cache,d.index,item,ignore) }
            catalog_tree_sort_children(&cache.nodes,d.index,nil)
        }
        release_explorer_batch(p)
        cache.rows_valid=false
    }
    if !cache.projection_valid || cache.match_hash!=signature {
        first=0
        cache.match_hash=signature
        cache.filtering=filtering; cache.projection_valid=true; cache.rows_valid=false
        for &node in cache.nodes { node.visible=false; node.visible_count=0 }
    }
    // Mark just the new matches and their ancestor chains between keystrokes.
    query:=catalog_tree_lower_text(text_get(&a.query))
    for i in first..<len(cache.nodes) {
        node:=&cache.nodes[i]
        if !node.physical || filtering && !e.fuzzy_match_lowered(query,node.sort_label) { continue }
        for at:=i; at>=0 && !cache.nodes[at].visible; {
            cache.nodes[at].visible=true
            at=cache.nodes[at].parent
            if at>=0 { cache.nodes[at].visible_count+=1 }
        }
    }
}

explorer_preview_request :: proc(a:^Editor,cache:^Catalog_Tree_Cache) {
    p:=&cache.preview
    if p.worker!=nil || p.scope_pending { return }
    context.allocator=runtime.heap_allocator()
    requests:=make([dynamic]Explorer_Directory,context.temp_allocator)
    selected:=""
    if directory_view_active(a) { selected=catalog_tree_path_key(.Directory,a.source_view_selection.path) }
    if cache.filtering {
        for p.search_cursor<len(cache.nodes) && len(requests)<256 {
            i:=p.search_cursor; p.search_cursor+=1
            node:=&cache.nodes[i]
            if node.preview_pending && node.physical && node.row.exclusion==.None { append(&requests,{index=i,path=node.row.directory}) }
        }
    } else {
        if i,ok:=cache.paths[selected]; ok && cache.nodes[i].physical && cache.nodes[i].preview_pending && cache.nodes[i].row.exclusion==.None {
            append(&requests,{index=i,path=cache.nodes[i].row.directory})
        }
        if len(requests)==0 && p.checked_rows==cache.row_builds { return }
        p.checked_rows=cache.row_builds
        for row in cache.rows {
            if !row.expanded || row.key==selected { continue }
            i:=cache.paths[row.key]
            if cache.nodes[i].preview_pending { append(&requests,{index=i,path=row.directory}) }
            if len(requests)>=256 { break }
        }
    }
    if len(requests)==0 { return }
    mem.dynamic_arena_init(&p.arena)
    p.requests=make([dynamic]Explorer_Directory,len(requests),mem.dynamic_arena_allocator(&p.arena))
    copy(p.requests[:],requests[:])
    p.stop=false; p.owner=a.persistence.owner
    p.worker=thread.create(explorer_preview_worker); p.worker.data=p; thread.start(p.worker)
}

// Files opened before publication already own their bytes. Attach foreign
// highlighting and outlines without rereading disk or moving the viewport.
refresh_preview_source :: proc(a:^Editor) {
    content:=a.source_view_content
    if !content.available || !content.whole_file { return }
    if a.catalog!=nil && a.awaiting_index {
        reset,start,target,offset:=a.source_view_reset_scroll,a.source_view_start_line,a.source_view_target_line,a.source_view_reveal_offset
        set_source_view_content(a,content,rebuild=true)
        a.source_view_reset_scroll=reset; a.source_view_start_line=start
        a.source_view_target_line=target; a.source_view_reveal_offset=offset
    } else if a.source_outline.excluded!=(editor_source_exclusion(a,content.file)!=.None) {
        source_outline_rebuild(a)
    }
}
