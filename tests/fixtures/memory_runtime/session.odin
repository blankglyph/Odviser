package sample

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import trace "../../../src/tracking"

observe :: proc(run:string, take_optional_branch:bool)->trace.Snapshot {
    heap:=runtime.heap_allocator()
    t:mem.Tracking_Allocator
    mem.tracking_allocator_init(&t,heap,heap)
    defer mem.tracking_allocator_destroy(&t)
    t.bad_free_callback=mem.tracking_allocator_bad_free_callback_add_to_array
    a:=mem.tracking_allocator(&t)
    for _ in 0..<2 { retained(a) }
    waiting:=pending(a)
    balanced(a)
    skipped(take_optional_branch,a)
    // The tracker rejects this live foreign pointer before calling the backing heap.
    foreign_block:=new(int,heap)
    rejected(foreign_block,a)
    free(foreign_block,heap)
    report:=trace.Snapshot{format=trace.FORMAT,run=run,tracker="workload",checkpoint="before final cleanup",
        target=strings.to_lower(fmt.aprintf("%v_%v",ODIN_OS,ODIN_ARCH))}
    report.sources["workload.odin"]=trace.source_hash(#load("workload.odin"))
    report.sources["session.odin"]=trace.source_hash(#load("session.odin"))
    report.records=trace.capture(&t,filepath.dir(#file),context.allocator)
    free(waiting,a)
    // Clean up each remaining payload after capturing, without modifying the map during traversal.
    remaining:=[dynamic]rawptr{}
    for p in t.allocation_map { append(&remaining,p) }
    for p in remaining { free(p,a) }
    delete(remaining)
    return report
}
