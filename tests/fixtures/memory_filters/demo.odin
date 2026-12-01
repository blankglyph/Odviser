package filters

import "core:mem"
import "core:strings"
import other "./other"

Holder :: struct { name: string }
store :: proc(h: ^Holder) { h.name = strings.clone("owned") }
release :: proc(h: ^Holder) { delete(h.name) }

first :: proc() {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    bytes, _ := mem.dynamic_arena_alloc_bytes(&arena, 16)
    _ = len(bytes)
    owner: Holder
    store(&owner)
    release(&owner)
    other.second()
}
