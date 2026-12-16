package engine

import "core:os"
import "core:slice"
import "core:strings"

// The encoder already owns a copy of the graph/node arrays for literal
// storage. Copy the other lists before changing their keys for disk.
prepare_disk_identities :: proc(p:^Project,root:string) {
    p.annotations=slice.clone_to_dynamic(p.annotations[:])
    p.documentation=slice.clone_to_dynamic(p.documentation[:])
    p.layouts=slice.clone_to_dynamic(p.layouts[:])
    p.types=slice.clone_to_dynamic(p.types[:])
    p.generated=slice.clone_to_dynamic(p.generated[:])
    p.config.loaded_packages=slice.clone_to_dynamic(p.config.loaded_packages[:])
    p.config.library_roots=slice.clone_to_dynamic(p.config.library_roots[:])
    p.config.collections=slice.clone_to_dynamic(p.config.collections[:])
    p.config.entry_package=project_relative_name(root,p.config.entry_package)
    p.config.working_directory=project_relative_name(root,p.config.working_directory)
    project_identities(p,root,true)
}

// Authored declarations and generated-file hashes already use unprefixed
// paths relative to the project. Leave external paths unchanged.
project_relative_name :: proc(root,path:string) -> string {
    if os.is_absolute_path(path) && path_is_within(root,path) {
        if rel,ok:=relative_path(root,path); ok { return rel }
    }
    return path
}

project_identities :: proc(p:^Project,root:string,saving:bool) {
    // Declarations in the same package share a path. Reuse its conversion
    // only within this root and direction, never across project switches.
    paths:=make(map[string]string,context.temp_allocator)
    for &item in p.annotations { item.key=declaration_identity(root,item.key,saving,&paths) }
    for &item in p.documentation { item.key=declaration_identity(root,item.key,saving,&paths) }
    for &layout in p.layouts {
        layout.key=layout_identity(root,layout.key,saving,&paths)
        if len(layout.relationship_keys)==0 { continue }
        if saving { layout.relationship_keys=slice.clone_to_dynamic(layout.relationship_keys[:]) }
        for &key in layout.relationship_keys { key=declaration_identity(root,key,saving,&paths) }
    }
    for &decl in p.types { decl.package_dir=project_relative_name(root,decl.package_dir) }
    for &record in p.generated { record.path=project_relative_name(root,record.path) }
    for &g in p.graphs {
        g.package_dir=project_relative_name(root,g.package_dir)
        for &node in g.nodes {
            node.callee=declaration_identity(root,node.callee,saving,&paths)
            node.source.file=project_identity_path(root,node.source.file,saving)
        }
    }
    for &path in p.config.loaded_packages { path=project_identity_path(root,path,saving) }
    for &path in p.config.library_roots { path=project_identity_path(root,path,saving) }
    for &c in p.config.collections { c.path=project_identity_path(root,c.path,saving) }
    if saving {
        p.config.exclusions=disk_analysis_exclusions(root,p.config.exclusions)
    } else {
        for &path in p.config.exclusions.paths { path=project_identity_path(root,path,false) }
    }
    // An explicit local executable must stay distinct from a command on PATH.
    p.config.compiler=project_identity_path(root,p.config.compiler,saving)
    p.config.odin_root=project_identity_path(root,p.config.odin_root,saving)
}

// The project, scope editor and reports can all borrow live rule slices.
// Resolve relative rules against the project, never the process directory.
disk_analysis_exclusions :: proc(root:string,scope:Analysis_Exclusions) -> Analysis_Exclusions {
    saved:=scope
    saved.paths=slice.clone(scope.paths)
    for &rule in saved.paths {
        if rule=="" { continue }
        path:=resolve_path(root,rule)
        if path_is_within(root,path) { rule=project_identity_path(root,path,true) }
    }
    return saved
}

// Only paths rooted in this project become ./ bookmarks. In particular a
// sibling dependency must not follow the project when it moves.
project_identity_path :: proc(root,path:string,saving:bool) -> string {
    if root=="" || path=="" { return path }
    if saving {
        if !os.is_absolute_path(path) || !path_is_within(root,path) { return path }
        if rel,ok:=relative_path(root,path); ok {
            return "." if rel=="." || rel=="" else cat("./",rel)
        }
    } else if path=="." || strings.has_prefix(path,"./") {
        resolved:=join_path(root,path)
        if path_is_within(root,resolved) { return resolved }
    }
    return path
}

// Package, import and foreign keys use canonical separators. Anonymous
// procedures are keyed by the parser's native file.fullpath and token offset.
declaration_identity :: proc(root,key:string,saving:bool,paths:^map[string]string=nil) -> string {
    split:=strings.index(key,"::")
    if split<=0 { return key }
    path:string; found:bool
    if paths!=nil { path,found=paths^[key[:split]] }
    if !found {
        path=project_identity_path(root,key[:split],saving)
        if paths!=nil { paths^[key[:split]]=path }
    }
    if path==key[:split] { return key }
    if !saving && !strings.has_prefix(key[split:],"::@proc:") { path=canonical_path(path) }
    return cat(path,key[split:])
}

// Body, procedure, type and import projections historically used plain
// relative filenames. Preserve those keys, but keep external files absolute
// even when they are on a different drive.
projection_file_identity :: proc(root,file:string) -> string {
    if file=="" { return "" }
    if path_is_within(root,file) {
        if rel,ok:=relative_path(root,file); ok { return rel }
    }
    return canonical_path(file)
}

// A call path stores two triples (declaration, source filename, offset).
// Locate separators from the declaration suffix and .odin filename so drive
// letters and the offset in a nested procedure key are not field separators.
call_layout_endpoint :: proc(root,text:string,saving:bool,paths:^map[string]string) -> (string,string,bool) {
    split:=strings.index(text,"::")
    if split<=0 { return "","",false }
    name:=split+2
    if strings.has_prefix(text[name:],"@proc:") { name+=len("@proc:") }
    end:=strings.index_byte(text[name:],':')
    if end<0 { return "","",false }
    end+=name
    file:=text[end+1:]
    ext:=strings.index(file,".odin:")
    if ext<0 { return "","",false }
    ext+=len(".odin")
    offset:=file[ext+1:]
    separator:=strings.index_byte(offset,':')
    if separator<=0 { return "","",false }
    entry:=declaration_identity(root,text[:end],saving,paths)
    source:=project_identity_path(root,file[:ext],saving)
    return cat(entry,":",source,":",offset[:separator+1]),offset[separator+1:],true
}

layout_identity :: proc(root,key:string,saving:bool,paths:^map[string]string=nil) -> string {
    call:=strings.has_prefix(key,"relationships:path:v")
    fields:=0
    if call { fields=4 }
    else if strings.has_prefix(key,"relationships:v") { fields=3 }
    else if strings.has_prefix(key,"overview:v") { fields=2 }
    else {
        // Upgrade older dependency layouts while their original relative
        // path can still be resolved against the project.
        if !strings.has_prefix(key,"body:v") && !strings.has_prefix(key,"procedure-root:v") &&
           !strings.has_prefix(key,"type-root:v") && !strings.has_prefix(key,"import-root:v") { return key }
        fields=2
    }
    rest:=key
    for _ in 0..<fields {
        colon:=strings.index_byte(rest,':')
        if colon<0 { return key }
        rest=rest[colon+1:]
    }
    prefix:=key[:len(key)-len(rest)]
    if call {
        first,tail,ok:=call_layout_endpoint(root,rest,saving,paths)
        if !ok { return key }
        if strings.has_prefix(tail,"::") { return cat(prefix,first,tail) } // no target
        second,options,valid:=call_layout_endpoint(root,tail,saving,paths)
        if !valid { return key }
        return cat(prefix,first,second,options)
    }
    if strings.has_prefix(key,"relationships:") || strings.has_prefix(key,"overview:") {
        return cat(prefix,declaration_identity(root,rest,saving,paths))
    }
    at:=strings.last_index(rest,"::")
    if at<=0 { return key }
    file:=rest[:at]
    if !os.is_absolute_path(file) && !strings.has_prefix(file,"../") { return key }
    return cat(prefix,projection_file_identity(root,resolve_path(root,file)),rest[at:])
}
