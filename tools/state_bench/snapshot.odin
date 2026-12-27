// Untimed regression capture. Keep this traversal out of both the engine and
// the timed driver path. Line numbers in the output are not object identities.
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import e "../../src/engine"

// Exercise an actual deferred cache hit and syntax attachment. Never use the
// source project's workspace, and never silently compare two cold catalogs.
cached_catalog :: proc(root:string,cfg:^e.Config,c:^e.Catalog) -> bool {
    dir,err:=os.make_directory_temp("","odviser-state-",context.allocator)
    if err!=nil { return false }
    defer os.remove_all(dir)
    path:=e.index_cache_path(dir)
    {
        scratch:mem.Dynamic_Arena
        mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
        defer mem.dynamic_arena_destroy(&scratch)
        context.allocator=mem.dynamic_arena_allocator(&scratch)
        _=e.build_catalog(root,cfg,cache_path=path)
    }
    syntax:e.Catalog_Syntax
    e.build_catalog_into(c,root,cfg,nil,path,&syntax)
    if !c.syntax_pending || syntax.stale || len(syntax.files)==0 { return false }
    e.apply_catalog_syntax(c,&syntax)
    return true
}

snapshot_path :: proc(root,file:string)->string {
    if e.path_is_within(ODIN_ROOT,file) && !e.path_is_within(root,file) {
        return e.cat("odin/",e.projection_file_identity(ODIN_ROOT,file))
    }
    return e.projection_file_identity(root,file)
}

print_snapshot :: proc(idx:^e.State_Index) {
    root:=idx.catalog.root
    names:map[^e.Catalog_Entry]string
    paths:map[string]string
    for &d in idx.catalog.entries {
        file:=d.source.file
        if file not_in paths { paths[file]=snapshot_path(root,file) }
        names[&d]=fmt.aprintf("%s:%d:%s.%s",paths[file],d.source.offset,d.package_name,d.name)
    }
    fmt.printf("State-v1 ready=%t incomplete=%t unbound=%d unresolved=%d\n",
        idx.ready,idx.incomplete,idx.unbound_stores,idx.unresolved_destinations)
    for x in idx.scope.excluded {
        fmt.printf("exclude %q %t %v\n",e.projection_file_identity(root,x.path),x.directory,x.reason)
    }
    gap_ids:map[^e.State_Gap]int
    for &g,i in idx.gaps {
        gap_ids[&g]=i
        fmt.printf("gap %d %q %q %d %d %q %q\n",i,names[g.entry],snapshot_path(root,g.source.file),
            g.source.offset,g.source.end_offset,g.reason,g.destination)
    }
    for s,i in idx.sites {
        op:=""
        if s.assignment!=nil { op=s.assignment.op.text }
        fmt.printf("site %d %q %q %d %d %q %q %v %v %d %q %q %t %t %q %q\n",
            i,names[s.entry],paths[s.source.file],s.source.offset,s.source.end_offset,names[s.target.owner],
            s.target.field,s.kind,s.root,s.root_offset,s.path,names[s.replaced],s.conditional,s.deferred,
            op,e.source_slice(s.entry.file,s.value))
    }

    // Include unused fields and fields affected only by a parent replacement.
    targets:map[e.State_Target]bool
    for key in idx.by_target { targets[key]=true }
    for d in idx.records {
        if !d.project_source || idx.owners[d]!=.Ready { continue }
        for f in e.state_structure(d).fields.list { for id in f.names {
            field:=e.name_of(id)
            if field!="" && field!="_" { targets[{d,field}]=true }
        } }
    }
    ordered:=make([dynamic]e.State_Target)
    for key in targets { append(&ordered,key) }
    slice.sort_by(ordered[:],proc(a,b:e.State_Target)->bool {
        x,y:=a.owner.source,b.owner.source
        if x.file!=y.file { return x.file<y.file }
        if x.offset!=y.offset { return x.offset<y.offset }
        if a.owner.name!=b.owner.name { return a.owner.name<b.owner.name }
        return a.field<b.field
    })
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    for key in ordered {
        mem.dynamic_arena_free_all(&scratch)
        q:=e.state_query(idx,key)
        fmt.printf("query %q %q %v %d %d\n",names[key.owner],key.field,q.status,q.writers,q.readers)
        for dest in q.possible_destinations {
            fmt.printf("possible %d %v\n",gap_ids[dest.gap],dest.confidence)
        }
        for row in q.occurrences {
            fmt.printf("hit %d %v %v %q %q\n",row.id,row.evidence,row.confidence,row.op,row.rhs)
        }
        for group in q.procedures {
            fmt.printf("group %q %d %d %v\n",names[group.entry],group.reads,group.writes,group.indices[:])
        }
        init:=q.package_initialization
        fmt.printf("init %d %d %v\n",init.reads,init.writes,init.indices[:])
    }
}
