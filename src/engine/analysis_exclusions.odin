package engine

import "core:strings"

Exclusion_Reason :: enum { None, Path, Parent, Tests }
Excluded_Source :: struct { path:string, directory:bool, reason:Exclusion_Reason }

// Resolved rules and candidates have canonical separators. Compare whole
// components so excluding archive does not also exclude archive_live.
analysis_path_exclusion :: proc(rules:[]string,path:string) -> Exclusion_Reason {
    result:=Exclusion_Reason.None
    for rule in rules {
        if rule=="" || len(rule)>len(path) { continue }
        prefix:=path[:len(rule)]
        when ODIN_OS==.Windows { if !strings.equal_fold(prefix,rule) { continue } }
        else { if prefix!=rule { continue } }
        if len(rule)==len(path) { result=.Path; continue }
        if path[len(rule)]=='/' || rule[len(rule)-1]=='/' { return .Parent }
    }
    return result
}

source_exclusion :: proc(rules:Analysis_Exclusions,root,path:string,directory:=false,scope:=Catalog_Test_Scope{}) -> Exclusion_Reason {
    if path=="" || len(rules.paths)==0 && !rules.tests { return .None }
    context.allocator=context.temp_allocator
    canonical:=canonical_path(path)
    if why:=analysis_path_exclusion(rules.paths,canonical); why!=.None { return why }
    if rules.tests && source_is_test(canonical,root,scope,directory) { return .Tests }
    return .None
}

// Shared by discovery, explicit package loads, import traversal and change
// detection. Excluded directories are never enumerated. File placeholders
// carry no AST, declarations, source bytes, or memory-analysis inputs.
analysis_catalog_directory :: proc(s:^Index_State,path:string,children:^[dynamic]string,explicit_root:=false,markdown_paths:^[dynamic]string=nil) -> Catalog_Package_Files {
    if git_ignored(s.catalog.git_ignore,path) { return {path=path,excluded=true} }
    // The recursive walk skips links. Direct package probes (including a
    // previous source's directory during verification) bypass that walk.
    if children==nil || explicit_root {
        context.allocator=context.temp_allocator
        if path_is_within(s.catalog.root,path) && validate_plain_path(path)!="" {
            return {path=path,excluded=true}
        }
    }
    if why:=source_exclusion(s.config.exclusions,s.catalog.root,path,true,s.catalog.test_scope); why!=.None {
        if why!=.Parent { append(&s.catalog.excluded,{path,true,why}) }
        return {path=path,excluded=true}
    }
    guard_directory(s.guard,path,project_root=path==s.catalog.root)
    start:=len(markdown_paths) if markdown_paths!=nil else 0
    pkg:=read_catalog_directory(path,children,s.job,s.catalog.git_ignore,markdown_paths)
    // A tracked non-source file may keep this directory visible even if
    // Git hides every Odin file. Imports still need an unresolved edge.
    if pkg.ignored_odin && !pkg.found { s.excluded_packages[cat(path,"::package")]=true }
    if len(s.config.exclusions.paths)==0 && !s.config.exclusions.tests { return pkg }
    if markdown_paths!=nil {
        kept:=start
        for file in markdown_paths^[start:] {
            if source_exclusion(s.config.exclusions,s.catalog.root,file,false,s.catalog.test_scope)==.None {
                markdown_paths^[kept]=file; kept+=1
            }
        }
        resize(markdown_paths,kept)
    }
    kept:=0
    for file in pkg.files {
        if why:=source_exclusion(s.config.exclusions,s.catalog.root,file.fullpath,false,s.catalog.test_scope); why!=.None {
            append(&s.catalog.excluded,{file.fullpath,false,why}); continue
        }
        pkg.files[kept]=file; kept+=1
    }
    if kept==0 && pkg.found { s.excluded_packages[cat(path,"::package")]=true }
    resize(&pkg.files,kept); pkg.found=kept>0
    return pkg
}
