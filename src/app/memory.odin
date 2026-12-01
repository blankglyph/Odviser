package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"

// Destroy an arena whose memory may still be referenced by mistake. Debug
// builds overwrite its blocks first so a stale pointer reads obvious garbage
// (0xDD) instead of plausible old data, making smoke tests catch it.
// With -define:ODVISER_QUARANTINE=true the poisoned blocks are never returned
// to the heap, so a stale read always sees 0xDD rather than reused memory.
ODVISER_QUARANTINE :: #config(ODVISER_QUARANTINE,false)
destroy_arena :: proc(arena:^mem.Dynamic_Arena) {
    when ODIN_DEBUG {
        for block in arena.used_blocks { mem.set(block,0xDD,arena.block_size) }
        if arena.current_block!=nil { mem.set(arena.current_block,0xDD,arena.block_size) }
    }
    when ODVISER_QUARANTINE { arena^={}; return }
    mem.dynamic_arena_destroy(arena)
}

// Formatted status messages own one heap string, freed when the next formatted
// message replaces it, so frequent status updates don't accumulate. Plain
// literals can still be assigned to a.status directly.
set_status :: proc(a:^Editor,format:string,args:..any) {
    heap:=runtime.default_context().allocator
    next:=fmt.aprintf(format,..args,allocator=heap)
    delete(a.status_owned,heap); a.status_owned=next; a.status=next
}

// Make a.status independent of any arena that is about to be freed.
own_status :: proc(a:^Editor) {
    if len(a.status)==0 || raw_data(a.status)==raw_data(a.status_owned) { return }
    heap:=runtime.default_context().allocator
    next:=strings.clone(a.status,heap)
    delete(a.status_owned,heap); a.status_owned=next; a.status=next
}
