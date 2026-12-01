package other

import "core:mem"
import "core:strings"

second :: proc() {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    bytes, _ := mem.dynamic_arena_alloc_bytes(&arena, 16)
    _ = len(bytes)
    title := strings.clone("second")
    delete(title)
}
