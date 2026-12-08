package engine

import "base:runtime"
import "core:mem"
import ast "core:odin/ast"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"

// One store belongs to an editor project. The previous index job is joined
// before a new generation can replace a tree or discard a deleted file.
Syntax_Store :: struct { mutex:sync.Mutex, files:map[string]^Stored_Syntax }
Stored_Syntax :: struct { arena:mem.Dynamic_Arena, file:^ast.File, hash:u64, ok:bool }

free_stored_syntax :: proc(tree:^Stored_Syntax) {
    mem.dynamic_arena_destroy(&tree.arena)
    free(tree,runtime.heap_allocator())
}

destroy_syntax_store :: proc(store:^Syntax_Store) {
    for _,tree in store.files { free_stored_syntax(tree) }
    delete(store.files)
    store.files=nil
}

find_stored_syntax :: proc(store:^Syntax_Store,path,src:string,hash:u64) -> ^Stored_Syntax {
    if store==nil { return nil }
    sync.mutex_lock(&store.mutex); defer sync.mutex_unlock(&store.mutex)
    tree:=store.files[path]
    if tree!=nil && tree.hash==hash && tree.file.src==src { return tree }
    return nil
}

store_parsed_syntax :: proc(store:^Syntax_Store,path,src:string,hash:u64) -> ^Stored_Syntax {
    if tree:=find_stored_syntax(store,path,src,hash); tree!=nil { return tree }
    heap:=runtime.heap_allocator()
    tree:=new(Stored_Syntax,heap); tree.hash=hash
    mem.dynamic_arena_init(&tree.arena,heap,heap,block_size=16384,out_band_size=4096)
    context.allocator=mem.dynamic_arena_allocator(&tree.arena)
    tree.file,tree.ok=parse_catalog_source(path,strings.clone(src))
    sync.mutex_lock(&store.mutex); defer sync.mutex_unlock(&store.mutex)
    if store.files==nil { store.files=make(map[string]^Stored_Syntax,heap) }
    if old:=store.files[path]; old!=nil {
        // An interactive open can finish the same file as a whole-project request.
        if old.hash==hash && old.file.src==src { free_stored_syntax(tree); return old }
        delete_key(&store.files,path)
        free_stored_syntax(old)
    }
    store.files[tree.file.fullpath]=tree
    return tree
}

prune_syntax_store :: proc(store:^Syntax_Store,sources:[]Catalog_Source) {
    if len(store.files)==0 { return }
    live:=make(map[string]u64,len(sources),context.temp_allocator)
    for source in sources { live[source.path]=source.hash }
    obsolete:=make([dynamic]^Stored_Syntax,context.temp_allocator)
    for path,tree in store.files {
        hash,found:=live[path]
        if !found || tree.hash!=hash { append(&obsolete,tree) }
    }
    for tree in obsolete { delete_key(&store.files,tree.file.fullpath); free_stored_syntax(tree) }
}

// Inputs stay immutable even if the editor attaches a result before a background
// whole-project request finishes. Only the editor mutates published AST pointers.
Pending_Syntax :: struct {
    file:^ast.File, path,src:string, hash:u64, first,count:int,
}

read_pending_syntax :: proc(c:^Catalog,input:Pending_Syntax) -> (item:Catalog_Syntax_File,ok:bool) {
    tree:=store_parsed_syntax(c.syntax_store,input.path,input.src,input.hash)
    item={target=input.file,parsed=tree.file,first_entry=input.first,syntax=make([]Entry_Syntax,input.count)}
    return item,locate_declaration_syntax(tree.file,c.entries[input.first:][:input.count],item.syntax)
}

attach_stored_syntax :: proc(c:^Catalog,item:Catalog_Syntax_File) {
    if item.target not_in c.pending_syntax { return }
    attach_syntax_file(c,item)
    delete_key(&c.pending_syntax,item.target)
    c.syntax_pending=len(c.pending_syntax)>0
}

// Interactive navigation calls this for the selected declaration and for each
// definition whose syntax the projection actually inspects.
ensure_entry_syntax :: proc(c:^Catalog,entry:^Catalog_Entry) -> bool {
    if entry==nil { return true }
    return ensure_file_syntax(c,entry.file)
}

ensure_file_syntax :: proc(c:^Catalog,file:^ast.File) -> bool {
    if c==nil || !c.syntax_pending { return true }
    if c.syntax_store==nil { return false }
    input,missing:=c.pending_syntax[file]
    if !missing { return true }
    // The result arrays are scratch; the tree and source are owned by the store.
    context.allocator=context.temp_allocator
    item,ok:=read_pending_syntax(c,input)
    if !ok { c.syntax_stale=true; return false }
    attach_stored_syntax(c,item)
    return true
}

// Start a full syntax pass only for views that need it. Reuse the completed
// index job's allocator and cancellation/lifetime protocol.
request_all_syntax :: proc(j:^Job) {
    if j==nil || !job_done(j) || j.full_syntax_requested || j.syntax_store==nil || !j.catalog.syntax_pending { return }
    thread.join(j.worker); thread.destroy(j.worker)
    context.allocator=mem.dynamic_arena_allocator(&j.arena)
    j.full_syntax_requested=true
    for _,input in j.catalog.pending_syntax { append(&j.syntax_inputs,input) }
    slice.sort_by(j.syntax_inputs[:],proc(a,b:Pending_Syntax)->bool { return len(a.src)>len(b.src) })
    sync.mutex_lock(&j.mutex)
    j.index_progress={stage=.Syntax,total=len(j.syntax_inputs),full_syntax_pass=true}
    j.finished=false
    sync.mutex_unlock(&j.mutex)
    j.worker=thread.create(full_syntax_worker); j.worker.data=j; thread.start(j.worker)
}

full_syntax_worker :: proc(t:^thread.Thread) {
    bench_begin:=bench_now(); defer bench_end(.deferred_syntax,bench_begin)
    j:=(^Job)(t.data); context.allocator=mem.dynamic_arena_allocator(&j.arena)
    j.syntax.files=make([dynamic]Catalog_Syntax_File,len(j.syntax_inputs))
    valid:=make([]bool,len(j.syntax_inputs))
    Work :: struct { job:^Job, valid:[]bool }
    work:=Work{j,valid}
    s:=Index_State{job=j,catalog=&j.catalog,published=true}
    run_parallel_index(&s,len(j.syntax_inputs),&work,proc(raw:rawptr,i:int) {
        w:=(^Work)(raw); job:=w.job
        job.syntax.files[i],w.valid[i]=read_pending_syntax(&job.catalog,job.syntax_inputs[i])
        index_advance(job)
    })
    for ok in valid { if !ok { j.syntax.stale=true; break } }
    sync.mutex_lock(&j.mutex); j.finished=true; sync.mutex_unlock(&j.mutex)
}
