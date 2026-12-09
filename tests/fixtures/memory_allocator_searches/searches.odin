package allocator_searches

import "core:mem"

acquire :: proc(a:mem.Allocator)->^int { return new(int,a) }
relay :: proc(a:mem.Allocator)->^int { return acquire(a) }

individual :: proc() {
    p:=relay(context.allocator)
    free(p)
}
temporary :: proc() {
    _=relay(context.temp_allocator)
}
first :: proc() {
    one:mem.Dynamic_Arena
    mem.dynamic_arena_init(&one)
    defer mem.dynamic_arena_destroy(&one)
    _=relay(mem.dynamic_arena_allocator(&one))
}
second :: proc() {
    two:mem.Dynamic_Arena
    mem.dynamic_arena_init(&two)
    defer mem.dynamic_arena_destroy(&two)
    _=relay(mem.dynamic_arena_allocator(&two))
}

// The descriptor retains its original allocator across the context switch.
retained :: proc() {
    values:=make([dynamic]int,0,4,context.allocator)
    context.allocator=context.temp_allocator
    delete(values)
}
