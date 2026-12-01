package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import e "../engine"

editor_source_exclusion :: proc(a:^Editor,path:string,directory:=false) -> e.Exclusion_Reason {
    if c:=a.catalog; c!=nil { return e.source_exclusion(c.analysis_settings.exclusions,c.root,path,directory,c.test_scope) }
    if job:=a.index_job; job!=nil { return e.source_exclusion(job.config.exclusions,e.canonical_path(job.root),path,directory) }
    return .None
}

// Preferences survive cache deletion. In-place external projects keep them
// under Odviser, so changing scope never requires write access to the source.
analysis_scope_path :: proc(local,source,workspace:string) -> string {
    if local=="" || workspace=="" || source=="" { return "" }
    if !e.path_is_within(local,workspace) {
        if !e.same_path(source,workspace) { return "" }
        base:=e.join_path(e.metadata_dir(local),"analysis-scopes")
        return e.join_path(hashed_workspace(base,source),"exclusions.json")
    }
    return e.join_path(e.metadata_dir(workspace),"analysis-exclusions.json")
}

read_analysis_scope :: proc(local,path:string,fallback:e.Analysis_Exclusions) -> (e.Analysis_Exclusions,string) {
    if path=="" { return fallback,"" }
    if err:=e.validate_local_output(local,path); err!="" { return {},err }
    data,err:=os.read_entire_file(path,context.allocator)
    if err==.Not_Exist { return fallback,"" }
    if err!=nil { return {},fmt.aprintf("Cannot read analysis exclusions: %v",err) }
    scope:e.Analysis_Exclusions
    if json.unmarshal(data,&scope)!=nil { return {},fmt.aprintf("Invalid analysis exclusions file: %s",path) }
    return scope,""
}

// An empty target selects the test-file rule. Reload under the lock so two
// windows editing different paths preserve each other's choices.
save_analysis_exclusion :: proc(a:^Editor,target:string,exclude:bool) -> string {
    context.allocator=context.temp_allocator
    path:=analysis_scope_path(a.local_root,a.root,a.workspace_root)
    if a.protected_project || path=="" { return "No writable Odviser workspace for analysis settings." }
    lock_path:=e.cat(path,".lock")
    if err:=e.validate_local_output(a.local_root,lock_path); err!="" { return err }
    if err:=os.make_directory_all(filepath.dir(path)); err!=nil && err!=.Exist { return fmt.aprintf("Cannot create analysis settings directory: %v",err) }
    lock,err:=os.open(lock_path,{.Read,.Write,.Create})
    if err!=nil { return fmt.aprintf("Cannot open analysis settings lock: %v",err) }
    defer os.close(lock)
    if !e.lock_metadata_file(lock) { return "Cannot lock analysis settings." }
    scope,message:=read_analysis_scope(a.local_root,path,a.project.config.exclusions)
    if message!="" { return message }
    if target=="" { scope.tests=exclude } else {
        paths:[dynamic]string; found:=false
        for rule in scope.paths {
            if e.same_path(e.resolve_path(a.root,rule),target) {
                found=true; if !exclude { continue }
            }
            append(&paths,rule)
        }
        if exclude && !found {
            rule:=e.canonical_path(target)
            if e.path_is_within(a.root,target) { rule,_=e.relative_path(a.root,target) }
            append(&paths,rule)
        }
        scope.paths=paths[:]
    }
    data,encode_error:=json.marshal(scope,{pretty=true})
    if encode_error!=nil { return "Cannot encode analysis exclusions." }
    return e.write_metadata_file(path,data)
}

set_analysis_exclusion :: proc(a:^Editor,target:string,exclude:bool) {
    if err:=save_analysis_exclusion(a,target,exclude); err!="" { set_status(a,"%s",err); return }
    refresh_index(a,restart=true)
}
