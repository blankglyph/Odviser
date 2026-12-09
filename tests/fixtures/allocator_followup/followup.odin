package allocator_followup

import "core:mem"

// Both allocations use the same arena. Only the array records its allocator.
// A constrained strict search here must affect the later heap group.
arena_pair :: proc() {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    a := mem.dynamic_arena_allocator(&arena)
    buf := make([dynamic]int, 0, 4, a)
    p := new(int, a)
    delete(buf)
    free(p, a)
}

heap_value :: proc() -> ^int { return new(int) }
ordinary :: proc() { free(heap_value()) }
