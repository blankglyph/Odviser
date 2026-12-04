package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import e "../engine"

// Public inspection format, independent of project, workspace and cache
// versions. See docs/project-files.md for compatibility and path semantics.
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

save_exploration_catalog :: proc(destination:string,catalog:^e.Catalog) -> string {
    if err:=validate_project_open(destination); err!="" { return err }
    if catalog==nil || !os.is_absolute_path(catalog.root) || !e.same_path(catalog.root,destination) {
        return "Cannot export a catalog from a different source tree."
    }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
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
    if err!=nil { return "Could not encode the source catalog." }
    context.allocator=allocator
    return e.write_metadata_file(e.join_path(e.metadata_dir(destination),"catalog.json"),data)
}
