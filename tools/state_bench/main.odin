// Run with a source folder and optionally package.Type.field or package.global.
// No project metadata or caches are read or written by this driver.
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import e "../../src/engine"

main :: proc() {
    if len(os.args)<2 || len(os.args)>3 {
        fmt.eprintln("Usage: state-bench <source folder> [package.Type.field | package.global | --gaps]")
        os.exit(2)
    }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    start:=time.tick_now()
    c:=e.build_catalog(e.absolute_path(os.args[1]),&e.Config{odin_root=ODIN_ROOT})
    catalog_ms:=time.duration_milliseconds(time.tick_since(start))
    if c.file_count==0 || c.cancelled {
        fmt.eprintln("No catalog to analyze"); os.exit(2)
    }
    track:mem.Tracking_Allocator
    mem.tracking_allocator_init(&track,runtime.heap_allocator())
    defer mem.tracking_allocator_destroy(&track)
    storage:mem.Dynamic_Arena
    blocks:=mem.tracking_allocator(&track)
    mem.dynamic_arena_init(&storage,blocks,blocks); defer mem.dynamic_arena_destroy(&storage)
    idx:e.State_Index
    begin:=time.tick_now()
    {
        context.allocator=mem.dynamic_arena_allocator(&storage)
        idx=e.build_state_index(&c)
    }
    build_ms:=time.duration_milliseconds(time.tick_since(begin))
    // Sample the same 200 source-ordered sites on repeated runs. Include the
    // on-demand parent query and free its temporary output between samples.
    keys:[dynamic]e.State_Target
    for s in idx.sites { if s.target.owner!=nil { append(&keys,s.target) } }
    samples:[200]i64
    hits:=0
    if len(keys)>0 {
        for &elapsed,i in samples {
            key:=keys[i*len(keys)/len(samples)]
            {
                context.allocator=runtime.heap_allocator()
                tick:=time.tick_now()
                hits+=len(e.state_accesses(&idx,key))
                if key.field!="" {
                    parents:=e.state_parent_writes(&idx,key.owner)
                    hits+=len(parents); delete(parents)
                }
                elapsed=i64(time.tick_since(tick))
            }
        }
        slice.sort(samples[:])
    }
    fmt.printf("files=%d catalog_ms=%.3f state_ms=%.3f retained_bytes=%d sites=%d targets=%d gaps=%d query_p95_us=%.2f hits=%d\n",
        c.file_count,catalog_ms,build_ms,track.current_memory_allocated,len(idx.sites),len(idx.by_target),len(idx.gaps),f64(samples[189])/1000,hits)
    if len(idx.gaps)>0 {
        counts:map[string]int
        for gap in idx.gaps { counts[gap.reason]+=1 }
        for reason,count in counts { fmt.printf("Partial · %s (%d)\n",reason,count) }
    }
    if len(os.args)<3 { return }
    if os.args[2]=="--gaps" {
        for gap in idx.gaps {
            src:=gap.source
            fmt.printf("%s:%d:%d  %s  %s\n",src.file,src.line,src.column,
                gap.entry.name if gap.entry!=nil else "(catalog)",gap.reason)
        }
        return
    }
    parts:=strings.split(os.args[2],".")
    if len(parts)!=2 && len(parts)!=3 { fmt.eprintln("Expected package.Type.field or package.global"); os.exit(2) }
    owner:^e.Catalog_Entry
    for &entry in c.entries {
        if !entry.active || entry.test_file || entry.package_name!=parts[0] || entry.name!=parts[1] { continue }
        if entry.kind!=(e.Catalog_Kind.Type if len(parts)==3 else e.Catalog_Kind.Global) { continue }
        if owner!=nil { fmt.eprintln("Ambiguous declaration"); os.exit(2) }
        owner=&entry
    }
    if owner==nil { fmt.eprintln("Declaration not found"); os.exit(2) }
    field:=parts[2] if len(parts)==3 else ""
    print :: proc(idx:^e.State_Index,id:int,parent:bool) {
        s:=idx.sites[id]
        fmt.printf("%s:%d:%d  %s  %v  %s%s%s%s\n",s.source.file,s.source.line,s.source.column,s.entry.name,
            s.kind,s.path," (parent)" if parent else ""," (conditional)" if s.conditional else ""," (deferred)" if s.deferred else "")
    }
    target:=e.State_Target{owner,field}
    if field!="" {
        resolved,ok:=e.state_field_target(&idx,owner,field)
        if !ok { fmt.eprintln("Field not found or ambiguous"); os.exit(2) }
        target=resolved
    }
    for id in e.state_accesses(&idx,target) { print(&idx,id,false) }
    if field!="" {
        for id in e.state_parent_writes(&idx,target.owner) { print(&idx,id,true) }
    }
}
