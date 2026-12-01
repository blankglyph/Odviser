package cleanup_sample

import "core:mem"
import "base:runtime"

Project :: struct { cache: Cache }

review :: proc(project: ^Project, callback: proc([]u8)) {
    c := &project.cache
    pool := mem.dynamic_arena_allocator(&c.arena)
    local := make_bytes(pool)
    other := make_bytes(mem.dynamic_arena_allocator(&c.scratch))
    alias := local[:]
    { hidden := alias; _ = hidden }
    dropped := make([]u8, 4, pool)
    delete(dropped, pool)
    mem.dynamic_arena_free_all(&c.arena)
    _ = c.stored[0]
    callback(alias)
    alias = nil
    _ = len(alias)
    _ = len(other)
    late := make([]u8, 9, pool)
    _ = late
}

successive :: proc(flag: bool) {
    first, second: mem.Dynamic_Arena
    first_pool := mem.dynamic_arena_allocator(&first)
    a := make([]u8, 1, first_pool)
    b := make([]u8, 2, mem.dynamic_arena_allocator(&second))
    mem.dynamic_arena_free_all(&first)
    if flag {
        c := make([]u8, 3, first_pool)
        _ = c
    } else {
        mem.dynamic_arena_free_all(&first)
    }
    defer mem.dynamic_arena_free_all(&second)
    _ = len(a) + len(b)
}

Buffer :: struct {
    arena: mem.Dynamic_Arena,
    stored: []u8,
}

rebuild :: proc(cache: ^Buffer) {
    mem.dynamic_arena_reset(&cache.arena)
    _ = len(cache.stored)
    cache.stored, _ = mem.dynamic_arena_alloc_bytes(&cache.arena, 4)
    _ = len(cache.stored)
}

call_cleanup :: proc() {
    arena: mem.Dynamic_Arena
    allocator := mem.dynamic_arena_allocator(&arena)
    before := make([]u8, 5, allocator)
    reset_pool(&arena)
    _ = before[0]
    after := make([]u8, 7, allocator)
    _ = after
}

fixed_arena :: proc(arena: ^mem.Arena) {
    context.allocator = mem.arena_allocator(arena)
    item := new(int)
    mem.free_all()
    _ = item^
    mem.free_all(runtime.heap_allocator())
}
