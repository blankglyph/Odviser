package semantics

import "core:thread"
import "core:mem"

// Static-only. Never run a racing worker or access retired storage.
worker :: proc(data: rawptr) {
    p := (^int)(data)
    _ = p^
}

overlap :: proc() {
    p := new(int)
    t := thread.create_and_start_with_data(p, worker)
    free(p)
    thread.join(t)
    thread.destroy(t)
}

joined :: proc() {
    p := new(int)
    t := thread.create_and_start_with_data(p, worker)
    thread.join(t)
    free(p)
    thread.destroy(t)
}

mismatch :: proc() {
    p := new(int)
    free(p, context.temp_allocator)
}

restore :: proc() {
    saved := context.allocator
    context.allocator = context.temp_allocator
    p := new(int)
    context.allocator = saved
    free(p)
}

retired :: proc() {
    p := new(int, context.temp_allocator)
    free_all(context.temp_allocator)
    _ = p^
}

before_reset :: proc() {
    p := new(int, context.temp_allocator)
    _ = p^
    free_all(context.temp_allocator)
}

arena :: proc() {
    pool: mem.Dynamic_Arena
    mem.dynamic_arena_init(&pool)
    _ = new(int, mem.dynamic_arena_allocator(&pool))
    mem.dynamic_arena_free_all(&pool)
    mem.dynamic_arena_destroy(&pool)
}
