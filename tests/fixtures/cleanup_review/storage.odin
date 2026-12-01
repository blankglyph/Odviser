package cleanup_sample

import "core:mem"

Cache :: struct {
    arena, scratch: mem.Dynamic_Arena,
    stored: []u8,
}

reset_pool :: proc(pool: ^mem.Dynamic_Arena) {
    mem.dynamic_arena_reset(pool)
}

make_bytes :: proc(allocator: mem.Allocator) -> []u8 {
    return make([]u8, 16, allocator)
}

populate :: proc(cache: ^Cache) {
    cache.stored = make([]u8, 32, mem.dynamic_arena_allocator(&cache.arena))
    temporary := make([]u8, 8, mem.dynamic_arena_allocator(&cache.scratch))
    _ = temporary
}
