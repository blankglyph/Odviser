package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import e "../engine"
import trace "../tracking"

Tracking_View :: struct {
    panel,loaded,waiting_for_syntax:bool,
    input:Text_Buffer,
    overlay:^Tracking_Overlay,
    page,selected,record_page:int,
}
Tracking_Group :: struct {
    site:e.Cleanup_Site,
    match,comparison:string,
    records:[dynamic]int,
}
Tracking_Overlay :: struct {
    arena:^mem.Dynamic_Arena,
    snapshot:trace.Snapshot,
    groups:[dynamic]Tracking_Group,
    by_site:map[e.Source_Location][dynamic]int,
    by_procedure:map[e.Source_Location][dynamic]int,
    graph_nodes:map[e.Source_Location]map[e.Id][dynamic]int,
    matched:int,
}
Tracking_Position :: struct { file:string, line:int, bad:bool }
Tracking_Candidate :: struct {
    site:e.Cleanup_Site, fates:bit_set[e.Memory_Fate], bad_warning:bool,
}
Tracking_Index :: struct {
    candidates:map[Tracking_Position][dynamic]^Tracking_Candidate,
    file_status:map[string]string,
    different_build,other_source_changed:bool,
}

tracking_index :: proc(a:^Editor,s:^trace.Snapshot)->Tracking_Index {
    v:=&a.cleanup_review; idx:=&v.index
    index:=Tracking_Index{}
    defines:=slice.clone(s.defines); slice.sort(defines)
    current:=slice.clone(a.catalog.build_defines); slice.sort(current)
    index.different_build=s.target!=memory_report_target(a) || !slice.equal(defines,current)
    // Use only filenames and bytes already indexed by Odviser. Paths from a
    // report are lookup keys, never a request to open a local file.
    wanted:=make(map[Tracking_Position]bool)
    for r in s.records { wanted[{r.file,r.line,r.kind=="bad_free"}]=true; index.file_status[r.file]="File outside the indexed project" }
    paths:=make(map[string]string); seen:=make(map[string]bool)
    for file in a.catalog.files {
        if !e.path_is_within(a.root,file.fullpath) { continue }
        relative,ok:=e.relative_path(a.root,file.fullpath)
        if !ok { continue }
        hash,listed:=s.sources[relative]
        wanted_file:=relative in index.file_status
        if !listed && !wanted_file { continue }
        changed:=listed && hash!=trace.source_hash(transmute([]u8)file.src)
        if listed { seen[relative]=true }
        if changed { index.other_source_changed=true }
        if !wanted_file { continue }
        paths[file.fullpath]=relative
        if !listed { index.file_status[relative]="Build-time source digest unavailable" }
        else if changed { index.file_status[relative]="Source changed since this run" }
        else { index.file_status[relative]="" }
    }
    for file in s.sources { if !seen[file] { index.other_source_changed=true } }
    add :: proc(index:^Tracking_Index,wanted:map[Tracking_Position]bool,paths:map[string]string,site:e.Cleanup_Site,bad:bool)->^Tracking_Candidate {
        file,ok:=paths[site.source.file]; if !ok { return nil }
        key:=Tracking_Position{file,site.source.line,bad}
        if !wanted[key] || index.file_status[file]!="" { return nil }
        items:=index.candidates[key]
        for existing in items { if existing.site.source==site.source { return existing } }
        c:=new(Tracking_Candidate); c.site=site
        append(&items,c); index.candidates[key]=items; return c
    }
    for alloc,i in idx.allocations {
        if c:=add(&index,wanted,paths,alloc.site,false); c!=nil {
            for outcome in v.overview.allocations[i].outcomes { c.fates+= {outcome.fate} }
        }
    }
    for resize in idx.allocator_resizes { _=add(&index,wanted,paths,resize.site,false) }
    for rel in idx.releases { _=add(&index,wanted,paths,rel.site,true) }
    for w in v.overview.warnings {
        if w.kind!=.Allocator_Mismatch && w.kind!=.Double_Free { continue }
        key:=Tracking_Position{paths[w.site.source.file],w.site.source.line,true}
        candidates:=index.candidates[key]
        for c in candidates { if c.site.source==w.site.source { c.bad_warning=true } }
    }
    return index
}

tracking_match :: proc(index:^Tracking_Index,catalog:^e.Catalog,r:trace.Record)->Tracking_Group {
    if reason:=index.file_status[r.file]; reason!="" { return {match=reason} }
    if index.different_build { return {match="Build target or defines differ"} }
    key:=Tracking_Position{r.file,r.line,r.kind=="bad_free"}
    found:^Tracking_Candidate; wrong_procedure:=false
    candidates:=index.candidates[key]
    for c in candidates {
        if r.column>0 && c.site.source.column!=r.column { continue }
        d:=&catalog.entries[c.site.entry]
        if r.procedure!="" && r.procedure!=d.name && r.procedure!=fmt.tprintf("%s.%s",d.package_name,d.name) {
            wrong_procedure=true; continue
        }
        if found!=nil { return {match="Ambiguous source location"} }
        found=c
    }
    if found==nil {
        if wrong_procedure { return {match="Recorded procedure differs from the indexed procedure"} }
        return {match="No indexed operation of this kind at the source location"}
    }
    g:=Tracking_Group{site=found.site,match="Matched"}
    if index.other_source_changed {
        g.comparison="This site's compiled bytes match. Another file in the run manifest changed or is unavailable, so its static outcome cannot be compared reliably."
    } else if key.bad {
        g.comparison="The tracker rejected this pointer. Static analysis reports no bad-free hazard at this release site."
        if found.bad_warning { g.comparison="Static analysis flags this release site. The tracker rejected a pointer here. Its record gives no cause or allocation history." }
    } else if card(found.fates)>1 {
        outcomes:=make([dynamic]string)
        for fate in found.fates { append(&outcomes,memory_fate_title(fate)) }
        g.comparison=fmt.aprintf("Static paths include %s. The block was outstanding at this checkpoint. The record has no caller or branch identity.",strings.join(outcomes[:]," / "))
    } else if .Unreleased in found.fates {
        g.comparison="Static analysis traces no release. A block from this site was outstanding at the checkpoint."
    } else if .Released in found.fates {
        g.comparison="Static analysis traces a release. A block was still outstanding at this checkpoint. The release may occur later or on a different path."
    } else {
        for fate in found.fates { g.comparison=fmt.aprintf("Static analysis reports “%s”. The tracker still held a block at this checkpoint.",memory_fate_title(fate)) }
        if g.comparison=="" { g.comparison="The source operation matches. Its static allocation outcome is unknown." }
    }
    return g
}

tracking_overlay :: proc(a:^Editor,o:^Tracking_Overlay) {
    scratch:mem.Dynamic_Arena; mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    out:=context.allocator
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    index:=tracking_index(a,&o.snapshot)
    Group_Key :: struct { kind,file,procedure:string, line,column:int }
    grouped:=make(map[Group_Key]int)
    for r,i in o.snapshot.records {
        key:=Group_Key{r.kind,r.file,r.procedure,r.line,r.column}
        group,exists:=grouped[key]
        if !exists {
            g:=tracking_match(&index,a.catalog,r)
            g.comparison=strings.clone(g.comparison,out)
            group=len(o.groups); grouped[key]=group
            {
                context.allocator=out
                append(&o.groups,g)
                if g.match=="Matched" {
                    items:=o.by_site[g.site.source]; append(&items,group); o.by_site[g.site.source]=items
                    proc_site:=a.catalog.entries[g.site.entry].source
                    rows:=o.by_procedure[proc_site]; append(&rows,group); o.by_procedure[proc_site]=rows
                }
            }
        }
        context.allocator=out
        append(&o.groups[group].records,i)
        if o.groups[group].match=="Matched" { o.matched+=1 }
    }
}
tracking_discard :: proc(o:^Tracking_Overlay) {
    if o==nil { return }
    arena:=o.arena; mem.dynamic_arena_destroy(arena); free(arena,runtime.heap_allocator())
}
tracking_validate :: proc(s:^trace.Snapshot)->string {
    if s.format!=trace.FORMAT { return "Unsupported tracking snapshot format." }
    if s.records.allocator.procedure==nil { return "Missing tracking records array. An empty snapshot must contain an empty array." }
    for _,digest in s.sources {
        if !memory_hex_digest(digest) { return "Invalid SHA-256 source digest." }
    }
    if strings.trim_space(s.run)=="" || strings.trim_space(s.tracker)=="" || strings.trim_space(s.checkpoint)=="" || s.target=="" {
        return "The snapshot requires a run, tracker, checkpoint and target."
    }
    for r in s.records {
        if r.kind!="outstanding" && r.kind!="bad_free" { return "Unknown tracking record kind." }
        if r.line<0 || r.column<0 || r.size<0 || r.alignment<0 { return "Invalid tracking record coordinates or allocation size." }
    }
    return ""
}

tracking_path :: proc(a:^Editor)->(string,string) {
    return memory_output_path(a,"tracking-snapshot.json")
}

// Older versions included a hash of the absolute project path. Prefer the
// exact old name if it exists. After a move, only a unique candidate is safe
// to select. Leave the original bytes in place until an explicit import.
tracking_restore_path :: proc(a:^Editor)->(string,string) {
    path,err:=tracking_path(a)
    if err!="" || os.exists(path) { return path,err }
    dir:=e.metadata_dir(a.root)
    if !os.exists(dir) { return "","" }
    root:=e.canonical_path(a.root)
    when ODIN_OS==.Windows { root=strings.to_lower(root,context.temp_allocator) }
    old,old_err:=memory_output_path(a,fmt.tprintf("tracking-%s.json",memory_digest(root)[:32]))
    if old_err!="" || os.exists(old) { return old,old_err }
    files,io_err:=os.read_directory_by_path(dir,-1,context.temp_allocator)
    if io_err!=nil { return "","Cannot check for older tracking snapshots." }
    candidate:=""
    for file in files {
        name:=file.name
        if !strings.has_prefix(name,"tracking-") || !strings.has_suffix(name,".json") ||
           !memory_hex_digest(name[len("tracking-"):len(name)-len(".json")],32) { continue }
        if candidate!="" { return "","Multiple older tracking snapshots found. Import the desired run in Runtime observations." }
        candidate=name
    }
    if candidate=="" { return "","" }
    return memory_output_path(a,candidate)
}
tracking_import :: proc(a:^Editor,path:string,save:=true)->bool {
    // Parse and match a complete replacement before publishing it. A failed
    // import leaves both the active run and its workspace copy available.
    heap:=runtime.heap_allocator()
    arena:=new(mem.Dynamic_Arena,heap); mem.dynamic_arena_init(arena,heap,heap)
    context.allocator=mem.dynamic_arena_allocator(arena)
    o:=new(Tracking_Overlay); o.arena=arena
    installed:=false; defer if !installed { tracking_discard(o) }
    file,open_err:=os.open(path)
    if open_err!=nil { set_status(a,"Cannot open tracking snapshot: %v",open_err); return false }
    defer os.close(file)
    info,stat_err:=os.fstat(file,context.allocator)
    if stat_err!=nil || info.type!=.Regular || info.size>32*1024*1024 { a.status="Choose a regular tracking JSON file up to 32 MiB."; return false }
    data,read_err:=os.read_entire_file(file,context.allocator)
    body:=strings.trim_prefix(string(data),"\uFEFF")
    if read_err!=nil || json.unmarshal_string(body,&o.snapshot,.JSON)!=nil { a.status="Could not read tracking snapshot JSON."; return false }
    if err:=tracking_validate(&o.snapshot); err!="" { a.status=err; return false }
    tracking_overlay(a,o)
    if save {
        dest,path_err:=tracking_path(a); if path_err!="" { set_status(a,"%s",path_err); return false }
        if !e.same_path(dest,path) { if err:=e.write_metadata_file(dest,data); err!="" { set_status(a,"%s",err); return false } }
    }
    state:=&a.cleanup_review.tracking
    tracking_discard(state.overlay)
    state.overlay=o; installed=true; state.loaded=true; state.selected= -1; state.page=0; state.record_page=0
    if save { set_status(a,"Tracking run %s: %d of %d observations matched a static site.",o.snapshot.run,o.matched,len(o.snapshot.records)) }
    return true
}
tracking_restore :: proc(a:^Editor) {
    state:=&a.cleanup_review.tracking
    if a.root=="" { return }
    v:=&a.cleanup_review
    if state.loaded && (!v.ready || v.catalog==a.catalog && v.tests==a.include_tests) { return }
    context.allocator=context.temp_allocator
    path,err:=tracking_restore_path(a)
    if err!="" || path=="" {
        state.loaded=true; state.waiting_for_syntax=false
        if err!="" && !a.protected_project { set_status(a,"%s",err) }
        return
    }
    if !v.ready || v.check_on_use || v.catalog!=a.catalog || v.tests!=a.include_tests {
        prepare_cleanup_review(a)
        if !v.ready || v.catalog!=a.catalog || v.tests!=a.include_tests { state.waiting_for_syntax=true; return }
    }
    state.waiting_for_syntax=false; state.loaded=true
    _=tracking_import(a,path,false)
}
