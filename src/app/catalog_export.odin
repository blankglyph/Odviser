package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import e "../engine"

// Public inspection format, independent of project, workspace and cache
// versions. See docs/guides/project-files.md for compatibility and path semantics.
CATALOG_EXPORT_VERSION :: 2

Exploration_Report :: struct {
    format_version:int,
    source_root,analysis:string,
    file_count:int,
    declarations:[]Exploration_Declaration,
    relationships:[]Exploration_Relationship,
    diagnostics:[]Exploration_Diagnostic,
}

Exploration_Source :: struct {
    file:string,
    line,column,offset,end_offset:int,
}

Exploration_Declaration :: struct {
    key,name,package_name,package_path,kind,signature,members,documentation,restrictions:string,
    source:Exploration_Source,
    active,conditional,test_file,project_source:bool,
}

Exploration_Relationship :: struct {
    from_key,to_key,label,kind:string,
    unresolved,conditional:bool,
    source:Exploration_Source,
    nested_procedure:bool,
}

Exploration_Diagnostic :: struct {
    graph,node:u64,
    message:string,
    source:Exploration_Source,
    warning:bool,
}

// Locations repeat across many edges. Normalize each distinct filename
// once without modifying the live catalog, its keys or source text.
export_source :: proc(root:string,paths:^map[string]string,loc:e.Source_Location) -> Exploration_Source {
    file:=loc.file
    if file!="" {
        if path,ok:=paths[file]; ok { file=path }
        else {
            if !os.is_absolute_path(file) { file=e.join_path(root,file) }
            file=e.canonical_path(file)
            paths[loc.file]=file
        }
    }
    return {file,loc.line,loc.column,loc.offset,loc.end_offset}
}

stage_exploration_catalog :: proc(destination:string,catalog:^e.Catalog,owner:=e.Project_Root{}) -> (string,string) {
    if err:=validate_project_open(destination); err!="" { return "",err }
    if catalog==nil || !os.is_absolute_path(catalog.root) || !e.same_path(catalog.root,destination) {
        return "","Cannot export a catalog from a different source tree."
    }
    arena:mem.Dynamic_Arena
    // JSON encoding rewinds its scratch allocations. The encoded bytes must
    // survive that rewind and the path allocations made by the file writer.
    mem.dynamic_arena_init(&arena,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&arena)
    allocator:=context.allocator
    context.allocator=mem.dynamic_arena_allocator(&arena)
    report:=Exploration_Report{
        format_version=CATALOG_EXPORT_VERSION,source_root=catalog.root,
        analysis="Static Odin AST relationships. Calls, type uses, global/constant references and imports are conservative; unresolved/conditional connections are flagged. This is not runtime data flow. Non-Odin service and native worker implementations are outside this catalog.",
        file_count=catalog.file_count,
        declarations=make([]Exploration_Declaration,len(catalog.entries)),
        relationships=make([]Exploration_Relationship,len(catalog.relations)),
        diagnostics=make([]Exploration_Diagnostic,len(catalog.diagnostics)),
    }
    paths:=make(map[string]string)
    kinds:=[e.Catalog_Kind]string{.Package="Package",.Import="Import",.Procedure="Procedure",.Overload="Overload",
                                 .Type="Type",.Constant="Constant",.Global="Global",.Foreign="Foreign"}
    relations:=[e.Relation_Kind]string{.Import="Import",.Call="Call",.Type="Type",.Data="Data"}
    // Only read fields frozen at preview publication. Deferred syntax can
    // attach AST pointers to these entries while the report is encoded.
    for &entry,i in catalog.entries {
        report.declarations[i]={
            key=entry.key,name=entry.name,package_name=entry.package_name,package_path=entry.package_path,
            kind=kinds[entry.kind],signature=entry.signature,members=entry.members,
            documentation=entry.documentation,restrictions=entry.restrictions,source=export_source(catalog.root,&paths,entry.source),
            active=entry.active,conditional=entry.conditional,test_file=entry.test_file,project_source=entry.project_source,
        }
    }
    for edge,i in catalog.relations {
        report.relationships[i]={
            from_key=edge.from_key,to_key=edge.to_key,label=edge.label,kind=relations[edge.kind],
            unresolved=edge.unresolved,conditional=edge.conditional,nested_procedure=edge.nested_procedure,
            source=export_source(catalog.root,&paths,edge.source),
        }
    }
    for diagnostic,i in catalog.diagnostics {
        report.diagnostics[i]={
            graph=u64(diagnostic.graph),node=u64(diagnostic.node),message=diagnostic.message,
            source=export_source(catalog.root,&paths,diagnostic.source),warning=diagnostic.warning,
        }
    }
    data,err:=json.marshal(report,{pretty=true})
    if err!=nil { return "","Could not encode the source catalog." }
    context.allocator=allocator
    return e.stage_metadata_file(e.join_path(e.metadata_dir(destination),"catalog.json"),data,owner=owner)
}

// One explicit request can span replacement indexes. Each attempt borrows
// exactly one immutable catalog and can only produce a private temporary file.
Catalog_Export :: struct {
    owner:e.Project_Root,
    catalog:^e.Catalog,
    worker:^thread.Thread,
    guard:e.Source_Guard,
    tmp,err:string,
    stop,changed:bool,
}

catalog_source_check :: proc(c:^e.Catalog,guard:^e.Source_Guard=nil,stop:^bool=nil) -> (bool,string) {
    context.allocator=context.temp_allocator
    unreadable:string
    changes:=e.count_changed_sources(c.root,&c.analysis_settings,c.sources[:],verify_content=true,
        imported_directories=c.imported_directories[:],guard=guard,stop=stop,unreadable=&unreadable)
    if unreadable!="" { return false,fmt.aprintf("Could not verify source %s.",unreadable) }
    return changes!=0,""
}

catalog_export_worker :: proc(t:^thread.Thread) {
    w:=(^Catalog_Export)(t.data)
    context.allocator=context.temp_allocator
    if w.tmp=="" {
        path,err:=stage_exploration_catalog(w.catalog.root,w.catalog,w.owner)
        if err!="" { w.err=strings.clone(err,runtime.heap_allocator()); return }
        w.tmp=strings.clone(path,runtime.heap_allocator())
    }
    if sync.atomic_load(&w.stop) { return }
    changed,err:=catalog_source_check(w.catalog,&w.guard,&w.stop)
    w.changed=changed
    if err!="" { w.err=strings.clone(err,runtime.heap_allocator()) }
}

start_catalog_export :: proc(a:^Editor,c:^e.Catalog) {
    context.allocator=runtime.heap_allocator()
    w:=a.catalog_export
    if w==nil {
        w=new(Catalog_Export); a.catalog_export=w; w.catalog=c; w.owner=a.persistence.owner
    } else {
        thread.destroy(w.worker)
        e.destroy_source_guard(&w.guard)
    }
    // The editor and focus scan can consume the index guard independently.
    // Keep a separate guard across encoding, disk I/O and the final scan.
    e.begin_source_guard(&w.guard,c.root,&c.analysis_settings)
    w.worker=thread.create(catalog_export_worker,name="Prepare source catalog")
    w.worker.data=w; thread.start(w.worker)
}

discard_catalog_export :: proc(a:^Editor) {
    w:=a.catalog_export
    if w==nil { return }
    sync.atomic_store(&w.stop,true)
    thread.destroy(w.worker)
    e.destroy_source_guard(&w.guard)
    if w.tmp!="" && e.validate_plain_path(w.tmp)=="" { e.remove_metadata(w.tmp,w.owner) }
    heap:=runtime.heap_allocator()
    delete(w.tmp,heap); delete(w.err,heap); free(w,heap)
    a.catalog_export=nil
}

publish_catalog_export :: proc(root,tmp:string,owner:=e.Project_Root{}) -> string {
    path:=e.join_path(e.metadata_dir(root),"catalog.json")
    if err:=e.validate_plain_path(path); err!="" { return err }
    if err:=e.validate_plain_path(tmp); err!="" { return err }
    return e.publish_staged_metadata(tmp,path,true,false,owner)
}
