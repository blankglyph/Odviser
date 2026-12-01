package lifetimes

import "core:mem"

Holder :: struct { value:^int }

shared_field :: proc(holder:^Holder) {
    holder.value = new(int, context.temp_allocator)
}

reset_when :: proc(a: mem.Allocator, enabled: bool) {
    if enabled { free_all(a) }
}

temp_deferred :: proc() {
    defer free_all(context.temp_allocator)
    _ = new(int, context.temp_allocator)
}

temp_conditional :: proc(enabled: bool) {
    _ = new(int, context.temp_allocator)
    reset_when(context.temp_allocator, enabled)
}

temp_enabled :: proc() {
    _ = new(int, context.temp_allocator)
    reset_when(context.temp_allocator, true)
}

temp_disabled :: proc() {
    free_all(context.temp_allocator)
    _ = new(int, context.temp_allocator)
    reset_when(context.temp_allocator, false)
}

same_branch :: proc(enabled: bool) {
    if enabled {
        _ = new(int, context.temp_allocator)
        free_all(context.temp_allocator)
    }
}

arena_destroyed :: proc(d: ^mem.Dynamic_Arena) {
    _ = new(int, mem.dynamic_arena_allocator(d))
    mem.dynamic_arena_destroy(d)
}

arena_individual_attempt :: proc(d: ^mem.Dynamic_Arena) {
    a := mem.dynamic_arena_allocator(d)
    p := new(int, a)
    free(p, a)
    free_all(context.temp_allocator)
}

individual_release :: proc(b: ^mem.Buddy_Allocator) {
    a := mem.buddy_allocator(b)
    p := new(int, a)
    free(p, a)
    free_all(a)
}
