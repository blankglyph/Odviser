package context_paths

import "core:mem"
import "core:thread"

use_storage :: proc(pool: mem.Allocator = context.allocator) {
    data := make([dynamic]int, 0, 1, pool)
    context.allocator = context.temp_allocator
    append(&data, 1, 2, 3)
    delete(data)
}

relay :: proc(pool: mem.Allocator) {
    use_storage(pool)
}

outer :: proc() {
    first, second, scratch: mem.Dynamic_Arena
    context.allocator = mem.dynamic_arena_allocator(&first)
    {
        context.temp_allocator = mem.dynamic_arena_allocator(&scratch)
        {
            context.allocator = mem.dynamic_arena_allocator(&second)
            relay(context.temp_allocator)
        }
        relay(context.allocator)
        mem.dynamic_arena_free_all(&scratch)
    }
    mem.dynamic_arena_destroy(&first)
    mem.dynamic_arena_destroy(&second)
    mem.dynamic_arena_destroy(&scratch)
}

other :: proc() {
    separate: mem.Dynamic_Arena
    context.allocator = mem.dynamic_arena_allocator(&separate)
    relay(context.allocator)
    mem.dynamic_arena_destroy(&separate)
}

defaults :: proc() {
    local: mem.Dynamic_Arena
    context.allocator = mem.dynamic_arena_allocator(&local)
    use_storage()
    mem.dynamic_arena_destroy(&local)
}

worker :: proc(data: rawptr) {
    p := new(int, context.temp_allocator)
    _ = p
    free_all(context.temp_allocator)
}

launch :: proc() {
    scratch: mem.Dynamic_Arena
    context.temp_allocator = mem.dynamic_arena_allocator(&scratch)
    t := thread.create_and_start_with_data(nil, worker)
    thread.join(t)
    thread.destroy(t)
    mem.dynamic_arena_destroy(&scratch)
}
