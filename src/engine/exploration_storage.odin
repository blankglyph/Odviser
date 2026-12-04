package engine

import "base:runtime"
import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strings"

// The two files are a single selection. If either changes after opening,
// Save must not silently switch destinations or replace someone else's work.
Exploration_Revision :: struct {
    loaded:bool,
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
    if owner!="" && owner!="." && !os.is_absolute_path(owner) ||
       p.exploration_source_version<0 || p.exploration_source_version>3 {
        return {},false,fmt.aprintf("Unrecognized exploration ownership in %s. File left intact.",path)
    }
    digest^=exploration_digest(data)
    return p,true,""
}

EXPLORATION_CONFLICT :: "Conflicting project.json and layout.json. Both files were preserved. Resolve the conflict in .odviser before reopening."

// A previous release could create a fresh sidecar while ignoring a legacy
// primary. Recover complementary entries, never choose between differing edits.
recover_exploration :: proc(current,older:^Project) -> bool {
    defaults:=new_project()
    if !reflect.equal(current.config,older.config,true) {
        if reflect.equal(current.config,defaults.config,true) { current.config=older.config }
        else if !reflect.equal(older.config,defaults.config,true) { return false }
    }
    if current.workspace=={} { current.workspace=older.workspace }
    else if older.workspace!={} && current.workspace!=older.workspace { return false }
    if len(older.graphs)+len(older.types)+len(older.generated)>0 {
        if len(current.graphs)+len(current.types)+len(current.generated)>0 { return false }
        current.graphs=older.graphs; current.types=older.types; current.generated=older.generated
    }
    current.next_id=max(current.next_id,older.next_id)
    notes:=make(map[string]int,context.temp_allocator)
    for item,i in current.annotations { notes[item.key]=i }
    for item in older.annotations {
        if i,ok:=notes[item.key]; ok {
            dest:=&current.annotations[i]
            if dest.notes!="" && item.notes!="" && dest.notes!=item.notes ||
               dest.tags!="" && item.tags!="" && dest.tags!=item.tags { return false }
            if dest.notes=="" { dest.notes=item.notes }
            if dest.tags=="" { dest.tags=item.tags }
            dest.favorite=dest.favorite || item.favorite
        } else { append(&current.annotations,item) }
    }
    layouts:=make(map[string]int,context.temp_allocator)
    for layout,i in current.layouts { layouts[layout.key]=i }
    for layout in older.layouts {
        if i,ok:=layouts[layout.key]; ok {
            if !reflect.equal(current.layouts[i],layout,true) { return false }
        } else { append(&current.layouts,layout) }
    }
    return true
}

resolve_exploration :: proc(root:string) -> (s:Exploration_Selection,message:string) {
    if err:=validate_project_metadata(root); err!="" { return {},err }
    primary,has_primary,err:=exploration_document(project_path(root),&s.revision.primary)
    if err!="" { return {},err }
    sidecar,has_sidecar,side_err:=exploration_document(join_path(metadata_dir(root),"layout.json"),&s.revision.sidecar)
    if side_err!="" { return {},side_err }
    if has_sidecar && sidecar.exploration_source=="" { return {},"layout.json is not an exploration document. File left intact." }
    s.revision.loaded=true
    owner:=primary.exploration_source
    if has_primary && sidecar.exploration_primary_hash!="" &&
       (!os.is_absolute_path(owner) || sidecar.exploration_source!=".") { return {},EXPLORATION_CONFLICT }
    authored:=has_primary && owner==""
    moved:=os.is_absolute_path(owner) && !same_path(owner,root)
    // An absolute owner inside a project-local exploration document gives
    // the old identity prefix. Never follow it to read or write another tree.
    s.sidecar=has_sidecar || authored || moved
    if has_sidecar { s.project=sidecar }
    else if has_primary { s.project=primary }
    else { s.project=new_project() }
    if authored && has_sidecar {
        s.project.graphs=primary.graphs; s.project.types=primary.types; s.project.generated=primary.generated
        s.project.next_id=max(s.project.next_id,primary.next_id)
    } else if has_primary && has_sidecar && owner=="." {
        return {},EXPLORATION_CONFLICT
    } else if os.is_absolute_path(owner) && s.sidecar {
        hash:=string(hex.encode(s.revision.primary[:]))
        if has_sidecar {
            if sidecar.exploration_primary_hash!="" {
                if sidecar.exploration_primary_hash!=hash { return {},EXPLORATION_CONFLICT }
            } else if sidecar.exploration_source!="." || !recover_exploration(&s.project,&primary) {
                return {},EXPLORATION_CONFLICT
            }
        }
        // Do not resurrect deleted notes on subsequent opens. Keep the old
        // primary byte-for-byte intact when migrating to a sidecar.
        s.project.exploration_primary_hash=hash
    }
    s.project.exploration_source="."
    s.project.exploration_source_version=0
    for &g in s.project.graphs { g.read_only=true }
    return
}

exploration_destination :: proc(root:string,sidecar:bool) -> string {
    if sidecar { return join_path(metadata_dir(root),"layout.json") }
    return project_path(root)
}

// This is the save destination. A moved legacy primary can be the input
// even when the new sidecar does not exist yet.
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
    saved.exploration_source="."; saved.exploration_source_version=0
    saved.exploration_primary_hash=s.project.exploration_primary_hash
    data,encode_err:=marshal_project(&saved,absolute_path(root))
    if encode_err!=nil { return "Cannot encode exploration metadata" }
    digest:=&s.revision.sidecar if s.sidecar else &s.revision.primary
    if failure:=write_metadata_file(path,data,require_new=digest^=={}); failure!="" {
        return strings.clone(failure,allocator)
    }
    digest^=exploration_digest(data)
    if revision!=nil { revision^=s.revision }
    p.exploration_source="."; p.exploration_source_version=0
    return ""
}
