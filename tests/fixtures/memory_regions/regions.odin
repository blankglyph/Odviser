package regions

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"

State :: struct {
    arena: virtual.Arena,
    cached: []u8,
    conditional, before, inside: string,
}

end_regions :: proc(a: ^virtual.Arena) {
    keep := make([]u8, 16, virtual.arena_allocator(a))
    mark := virtual.arena_temp_begin(a)
    scratch := make([]u8, 8, virtual.arena_allocator(a))
    virtual.arena_temp_end(mark)
    virtual.arena_free_all(a)
    _ = keep[0]
    _ = scratch
}

nested_regions :: proc(a: ^virtual.Arena) {
    outer := virtual.arena_temp_begin(a)
    middle := new(u8, virtual.arena_allocator(a))
    inner := virtual.arena_temp_begin(a)
    last := new(u8, virtual.arena_allocator(a))
    virtual.arena_temp_end(inner)
    virtual.arena_temp_end(outer)
    _ = middle
    _ = last
}

disabled_guard :: proc() -> string {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(true)
    return fmt.tprintf("still live")
}

same_temp :: proc() -> string {
    saved := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(saved == context.temp_allocator)
    return fmt.tprintf("same allocator")
}

guard_then_defer :: proc() {
    defer free_all(context.temp_allocator)
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    inside := fmt.tprintf("guard unwinds first")
    _ = inside
}

opposite_order :: proc() {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = false)
    defer free_all(context.temp_allocator)
    inside := fmt.tprintf("ordinary defer unwinds first")
    _ = inside
}

deferred_after_return :: proc() {
    keep := fmt.tprintf("before guard")
    defer {
        _ = len(keep)
        free_all(context.temp_allocator)
        _ = len(keep)
    }
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    inside := fmt.tprintf("inside guard")
    _ = inside
    return
}

conditional_guard :: proc(state: ^State, skip: bool) {
    ignore := skip
    defer free_all(context.temp_allocator)
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = ignore)
    ignore = true
    state.conditional = fmt.tprintf("captured at registration")
}

// The full reset can retire cached memory from a previous invocation.
rebuild :: proc(state: ^State) {
    virtual.arena_free_all(&state.arena)
    state.cached = make([]u8, 4, virtual.arena_allocator(&state.arena))
    mark := virtual.arena_temp_begin(&state.arena)
    scratch := make([]u8, 4, virtual.arena_allocator(&state.arena))
    virtual.arena_temp_end(mark)
    _ = scratch
}

make_text :: proc() -> string { return fmt.tprintf("same allocation site") }

scoped_calls :: proc(state: ^State) {
    state.before = make_text()
    {
        runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
        state.inside = make_text()
    }
    free_all(context.temp_allocator)
}

unsupported_free :: proc(a: ^virtual.Arena) {
    allocator := virtual.arena_allocator(a)
    keep := new(u8, allocator)
    free(keep, allocator)
    mark := virtual.arena_temp_begin(a)
    scratch := new(u8, allocator)
    virtual.arena_temp_end(mark)
    virtual.arena_free_all(a)
    _ = scratch
}

reset_now :: proc() { free_all(context.temp_allocator) }
reset_via_call :: proc() {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    live := fmt.tprintf("reachable by reset_now before scope exit")
    reset_now()
    _ = live
}

individual_before_reset :: proc(b: ^mem.Buddy_Allocator) {
    allocator := mem.buddy_allocator(b)
    freed := new(int, allocator)
    keep := new(int, allocator)
    free(freed, allocator)
    free_all(allocator)
    _ = keep
}
