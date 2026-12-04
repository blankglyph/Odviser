package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:sync"
import e "../engine"

editor_source_exclusion :: proc(a:^Editor,path:string,directory:=false) -> e.Exclusion_Reason {
    context.allocator=context.temp_allocator
    if c:=a.catalog; c!=nil { return e.source_exclusion(c.analysis_settings.exclusions,c.root,path,directory,c.test_scope) }
    if job:=a.index_job; job!=nil { return e.source_exclusion(job.config.exclusions,e.canonical_path(job.root),path,directory) }
    return .None
}

analysis_scope_path :: proc(workspace:string) -> string {
    return e.join_path(e.metadata_dir(workspace),"analysis-exclusions.json")
}

read_analysis_scope :: proc(root:string,fallback:e.Analysis_Exclusions,unavailable:^bool=nil) -> (e.Analysis_Exclusions,string) {
    if unavailable!=nil { unavailable^=false }
    if root=="" { return fallback,"" }
    path:=analysis_scope_path(root)
    if err:=e.validate_plain_path(path); err!="" { return {},err }
    data,err:=os.read_entire_file(path,context.allocator)
    if err==.Not_Exist { return fallback,"" }
    if unavailable!=nil && err!=nil && (err==.Permission_Denied || !os.is_directory(e.metadata_dir(root))) {
        unavailable^=true
        return fallback,""
    }
    if err!=nil { return {},fmt.aprintf("Cannot read analysis exclusions: %v",err) }
    scope:e.Analysis_Exclusions
    if json.unmarshal(data,&scope)!=nil { return {},fmt.aprintf("Invalid analysis exclusions file: %s",path) }
    return scope,""
}

// POSIX record locks are process-wide. Serialize local edits through close too.
analysis_scope_mutex:sync.Mutex

// An empty target selects the test-file rule. Reload under the lock so two
// windows editing different paths preserve each other's choices.
save_analysis_exclusion :: proc(a:^Editor,target:string,exclude:bool) -> string {
    context.allocator=context.temp_allocator
    if a.protected_project || a.root=="" {
        return "No writable Odviser workspace for analysis settings."
    }
    if err:=e.validate_project_metadata(a.root); err!="" { return err }
    path:=analysis_scope_path(a.root)
    lock_path:=e.cat(path,".lock")
    sync.mutex_lock(&analysis_scope_mutex); defer sync.mutex_unlock(&analysis_scope_mutex)
    lock,err:=e.open_metadata_lock(lock_path,a.persistence.owner)
    if err!="" { return err }
    defer os.close(lock)
    if !e.lock_metadata_file(lock) { return "Cannot lock analysis settings." }
    scope,message:=read_analysis_scope(a.root,a.project.config.exclusions)
    if message!="" { return message }
    if target=="" { scope.tests=exclude } else {
        resolved:=e.resolve_path(a.root,target)
        paths:[dynamic]string; found:=false
        for rule in scope.paths {
            if rule!="" && e.same_path(e.resolve_path(a.root,rule),resolved) {
                found=true; if !exclude { continue }
            }
            append(&paths,rule)
        }
        if exclude && !found { append(&paths,e.canonical_path(resolved)) }
        scope.paths=paths[:]
    }
    data,encode_error:=json.marshal(e.disk_analysis_exclusions(a.root,scope),{pretty=true})
    if encode_error!=nil { return "Cannot encode analysis exclusions." }
    return e.write_metadata_file(path,data,owner=a.persistence.owner)
}

set_analysis_exclusion :: proc(a:^Editor,target:string,exclude:bool) {
    if err:=save_analysis_exclusion(a,target,exclude); err!="" { set_status(a,"%s",err); return }
    refresh_index(a)
}
