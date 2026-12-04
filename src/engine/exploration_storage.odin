package engine

import "base:runtime"
import "core:crypto/sha2"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"

// The two files are a single selection. If either changes after opening,
// Save must not silently switch destinations or replace someone else's work.
Exploration_Revision :: struct {
    loaded,reset,use_sidecar:bool,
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
    s.revision.use_sidecar=s.sidecar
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
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    sidecar:bool
    {
        context.allocator=mem.dynamic_arena_allocator(&scratch)
        s,err:=resolve_exploration(root)
        if err!="" { return "" }
        sidecar=s.sidecar
    }
    return exploration_destination(root,sidecar)
}

// The initial decode established ownership and selected the destination.
// Exact content digests bind that decision to BOTH files, including absence.
check_project_revision :: proc(path:string,expected:[32]u8) -> string {
    if failure:=validate_plain_path(path); failure!="" { return failure }
    data,err:=os.read_entire_file(path,runtime.heap_allocator())
    if err==nil {
        defer delete(data,runtime.heap_allocator())
        if exploration_digest(data)==expected { return "" }
    } else if err==.Not_Exist {
        if expected=={} { return "" }
    } else { return fmt.aprintf("Cannot read %s: %v",path,err) }
    return fmt.aprintf("%s changed on disk. Reopen before saving. Existing files were preserved.",filepath.base(path))
}

// POSIX record locks are process-wide. Serialize local writers too, from
// opening the stable lock file until close. Stage the expensive work first.
project_write_mutex:sync.Mutex
write_project_document :: proc(path:string,data:[]u8,expected:^[32]u8,companion:="",other:=[32]u8{}) -> string {
    tmp,failure:=stage_metadata_file(path,data,context.temp_allocator)
    if failure!="" { return failure }
    defer os.remove(tmp)
    dir:=filepath.dir(path)
    lock_path:=join_path(dir,"project.lock")
    sync.mutex_lock(&project_write_mutex); defer sync.mutex_unlock(&project_write_mutex)
    if err:=validate_plain_path(lock_path); err!="" { return err }
    lock,io_err:=os.open(lock_path,{.Read,.Write,.Create})
    if io_err!=nil { return fmt.aprintf("Cannot open project lock: %v",io_err) }
    defer os.close(lock)
    if !lock_metadata_file(lock) { return "Cannot lock project metadata." }
    if err:=validate_plain_path(tmp); err!="" { return err }
    require_new:=false
    if expected!=nil {
        if companion!="" {
            if err:=check_project_revision(join_path(dir,companion),other); err!="" { return err }
        }
        if err:=check_project_revision(path,expected^); err!="" { return err }
        require_new=expected^=={}
    } else if err:=validate_plain_path(path); err!="" { return err }
    return publish_staged_metadata(tmp,path,true,require_new)
}

save_exploration_project :: proc(root:string,p:^Project,revision:^Exploration_Revision=nil) -> string {
    allocator:=context.allocator
    // The caller is usually a long-lived arena whose individual frees are no-ops.
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    if root=="" { return "No project folder is open" }
    expected:Exploration_Revision
    if revision!=nil && revision.loaded { expected=revision^ }
    else {
        s,err:=resolve_exploration(root)
        if err!="" { return strings.clone(err,allocator) }
        expected=s.revision
    }
    path:=exploration_destination(root,expected.use_sidecar)
    saved:=p^
    if saved.version!=FORMAT_VERSION { return "Unsupported project version" }
    saved.exploration_source="."
    data,encode_err:=marshal_project(&saved,absolute_path(root))
    if encode_err!=nil { return "Cannot encode exploration metadata" }
    digest:=exploration_digest(data)
    target,other:=&expected.primary,expected.sidecar
    companion:="layout.json"
    if expected.use_sidecar { target,other=&expected.sidecar,expected.primary; companion="project.json" }
    if failure:=write_project_document(path,data,target,companion,other); failure!="" {
        return strings.clone(failure,allocator)
    }
    target^=digest
    expected.reset=false
    if revision!=nil { revision^=expected }
    p.exploration_source="."
    return ""
}
