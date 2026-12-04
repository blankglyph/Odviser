package engine

import "base:runtime"
import "core:crypto/sha2"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"

// The two files are a single selection. If either changes after opening,
// Save must not silently switch destinations or replace someone else's work.
Exploration_Revision :: struct {
    loaded,reset:bool,
    primary,sidecar:[32]u8,
}

Exploration_Selection :: struct {
    project:Project,
    revision:Exploration_Revision,
    sidecar:bool,
}

exploration_digest :: proc(data:[]u8) -> (digest:[32]u8) {
    state:sha2.Context_256
    sha2.init_256(&state); sha2.update(&state,data); sha2.final(&state,digest[:])
    return
}

exploration_document :: proc(path:string,digest:^[32]u8) -> (p:Project,exists:bool,message:string) {
    if err:=validate_plain_path(path); err!="" { return {},false,err }
    data,err:=os.read_entire_file(path,runtime.heap_allocator())
    if err==.Not_Exist { return }
    if err!=nil { return {},false,fmt.aprintf("Cannot read %s: %v",path,err) }
    defer delete(data,runtime.heap_allocator())
    p,message=decode_project_file(path,data,exploration=true)
    if message!="" { return {},false,fmt.aprintf("%s: %s",path,message) }
    owner:=p.exploration_source
    if owner!="" && owner!="." && !os.is_absolute_path(owner) {
        return {},false,fmt.aprintf("Unrecognized exploration ownership in %s. File left intact.",path)
    }
    digest^=exploration_digest(data)
    return p,true,""
}

EXPLORATION_CONFLICT :: "Conflicting project.json and layout.json. Both files were preserved. Resolve the conflict in .odviser before reopening."

resolve_exploration :: proc(root:string) -> (s:Exploration_Selection,message:string) {
    if err:=validate_project_metadata(root); err!="" { return {},err }
    primary,has_primary,err:=exploration_document(project_path(root),&s.revision.primary)
    if err!="" { return {},err }
    sidecar,has_sidecar,side_err:=exploration_document(join_path(metadata_dir(root),"layout.json"),&s.revision.sidecar)
    if side_err!="" { return {},side_err }
    if has_sidecar && sidecar.exploration_source=="" { return {},"layout.json is not an exploration document. File left intact." }
    s.revision.loaded=true
    owner:=primary.exploration_source
    if owner=="." && has_sidecar { return {},EXPLORATION_CONFLICT }
    // Only "." denotes a portable exploration. Reserve any other primary
    // for its owner. Never consult an absolute owner or merge two documents.
    s.sidecar=has_sidecar || has_primary && owner!="."
    authored:=has_primary && owner==""
    if sidecar.exploration_source=="." {
        s.project=sidecar
        if authored {
            s.project.graphs=primary.graphs; s.project.types=primary.types; s.project.generated=primary.generated
            s.project.next_id=max(s.project.next_id,primary.next_id)
        }
    } else {
        s.revision.reset=has_sidecar || os.is_absolute_path(owner)
        if authored || owner=="." { s.project=primary }
        else { s.project=new_project() }
    }
    s.project.exploration_source="."
    for &g in s.project.graphs { g.read_only=true }
    return
}

exploration_destination :: proc(root:string,sidecar:bool) -> string {
    if sidecar { return join_path(metadata_dir(root),"layout.json") }
    return project_path(root)
}

exploration_project_path :: proc(root:string) -> string {
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch); defer mem.dynamic_arena_destroy(&scratch)
    sidecar:bool
    {
        context.allocator=mem.dynamic_arena_allocator(&scratch)
        s,err:=resolve_exploration(root)
        if err!="" { return "" }
        sidecar=s.sidecar
    }
    return exploration_destination(root,sidecar)
}

save_exploration_project :: proc(root:string,p:^Project,revision:^Exploration_Revision=nil) -> string {
    allocator:=context.allocator
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch); defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    s,err:=resolve_exploration(root)
    if err!="" { return strings.clone(err,allocator) }
    if revision!=nil && revision.loaded && revision^!=s.revision {
        return "Project metadata changed on disk. Reopen before saving. Both files were preserved."
    }
    path:=exploration_destination(root,s.sidecar)
    saved:=p^
    if saved.version!=FORMAT_VERSION { return "Unsupported project version" }
    saved.exploration_source="."
    data,encode_err:=marshal_project(&saved,absolute_path(root))
    if encode_err!=nil { return "Cannot encode exploration metadata" }
    digest:=&s.revision.sidecar if s.sidecar else &s.revision.primary
    if failure:=write_metadata_file(path,data,require_new=digest^=={}); failure!="" {
        return strings.clone(failure,allocator)
    }
    digest^=exploration_digest(data)
    s.revision.reset=false
    if revision!=nil { revision^=s.revision }
    p.exploration_source="."
    return ""
}
