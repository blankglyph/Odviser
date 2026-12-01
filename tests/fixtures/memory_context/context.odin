package memory_context

import rt "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:thread"

direct_only :: proc() {
    bytes, other: mem.Dynamic_Arena
    mem.dynamic_arena_init(&bytes)
    mem.dynamic_arena_init(&other)
    defer mem.dynamic_arena_destroy(&bytes)
    defer mem.dynamic_arena_destroy(&other)
    data, _ := mem.dynamic_arena_alloc_bytes(size=16, a=&bytes)
    kept, _ := mem.dynamic_arena_alloc_bytes_non_zeroed(&other, 8)
    mem.dynamic_arena_free_all(&bytes)
    _, _ = data[0], kept[0]
}

format_line :: proc() -> string { return fmt.tprintf("%d", 3) }
clone_line :: proc(a := context.temp_allocator) -> string { return strings.clone("copy", a) }

temp_override :: proc(scratch: ^virtual.Arena) {
    before := fmt.tprint("before")
    {
        context.temp_allocator = virtual.arena_allocator(scratch)
        p := fmt.tprintf("%d", 9)
        render := format_line
        via_pointer := render()
        via_default := clone_line()
        clone := clone_line
        via_indirect_default := clone()
        virtual.arena_free_all(scratch)
        _, _, _, _ = p[0], via_pointer[0], via_default[0], via_indirect_default[0]
    }
    after := fmt.tprint("after")
    free_all(context.temp_allocator)
    _, _ = before[0], after[0]
}

worker :: proc(_: rawptr) {
    child_temp := fmt.tprintf("%d", 1)
    free_all(context.temp_allocator)
    _ = child_temp[0]
}

spawner :: proc() {
    parent_temp := fmt.tprintf("%d", 2)
    handle := thread.create_and_start_with_data(nil, worker)
    thread.join(handle)
    thread.destroy(handle)
    free_all(context.temp_allocator)
    _ = parent_temp[0]
}

worker_with_context :: proc() {
    ordinary := new(int)
    formatted := fmt.tprintf("%d", 1)
    _, _ = ordinary^, formatted[0]
}

start_in_arena :: proc(ordinary_arena, temp_arena: ^virtual.Arena) {
    ctx := context
    ctx.allocator = virtual.arena_allocator(ordinary_arena)
    ctx.temp_allocator = virtual.arena_allocator(temp_arena)
    handle := thread.create_and_start(init_context=ctx, fn=worker_with_context)
    thread.join(handle)
    thread.destroy(handle)
    virtual.arena_free_all(ordinary_arena)
    virtual.arena_free_all(temp_arena)
}

copied_worker :: proc() {
    copied_temp := fmt.tprint("copied")
    context = rt.default_context()
    restored_temp := fmt.tprint("restored")
    restored_heap := new(int)
    free(restored_heap)
    _, _ = copied_temp, restored_temp
}

launch_copy :: proc(ctx: rt.Context) {
    thread.run(copied_worker, ctx)
}

copy_spawner :: proc() {
    owner_temp := fmt.tprint("owner")
    launch_copy(context)
    free_all(context.temp_allocator)
    _ = owner_temp[0]
}

custom_spawner :: proc(shared_arena: ^virtual.Arena) {
    ctx := rt.default_context()
    ctx.temp_allocator = virtual.arena_allocator(shared_arena)
    launch_copy(ctx)
}

guard_under_override :: proc(scratch: ^virtual.Arena) {
    context.temp_allocator = virtual.arena_allocator(scratch)
    rt.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    _ = fmt.tprint("custom")
}

optional_worker :: proc() {
    optional_regular := new(int)
    optional_temp := fmt.tprint("optional")
    free(optional_regular)
    _ = optional_temp
}

launch_optional :: proc(ctx: Maybe(rt.Context) = nil) {
    thread.run(optional_worker, ctx)
}

optional_callers :: proc(optional_arena: ^virtual.Arena) {
    ctx := context
    ctx.allocator = virtual.arena_allocator(optional_arena)
    ctx.temp_allocator = ctx.allocator
    launch_optional(ctx)
    launch_optional()
}

recursive_entry :: proc(depth: int) {
    recursive_temp := fmt.tprint("recursive")
    if depth > 0 { recursive_entry(depth-1) }
    _ = recursive_temp
}
