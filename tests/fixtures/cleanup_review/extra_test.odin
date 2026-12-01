package cleanup_sample

import "core:mem"

test_reset :: proc(pool: ^mem.Dynamic_Arena) {
    mem.dynamic_arena_free_all(pool)
}
