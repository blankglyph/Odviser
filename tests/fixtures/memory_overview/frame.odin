package memory_sample

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strings"

// The end-of-frame reset retires every temp allocation made this frame.
frame :: proc(state: ^State) {
    defer free_all(context.temp_allocator)
    state.title = fmt.tprintf("frame %d", 1)
    line := strings.concatenate({"a", "b"}, context.temp_allocator)
    append(&state.names, line)
    upper := strings.to_upper(line, context.temp_allocator)
    state.lookup[upper] = 1
}

// The guard retires only what this scope and its callees allocate.
scoped :: proc() -> int {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    kept := fmt.tprintf("kept")
    scratch_helper()
    return len(kept)
}

scratch_helper :: proc() {
    _ = fmt.tprintf("scratch")
}

outside_guard :: proc() -> int {
    before := fmt.tprintf("before")
    return len(before)
}

// arena_temp_end retires `inside` but not `early`.
regions :: proc(arena: ^virtual.Arena) -> int {
    early := make([]u8, 4, virtual.arena_allocator(arena))
    temp := virtual.arena_temp_begin(arena)
    inside := make([]u8, 8, virtual.arena_allocator(arena))
    virtual.arena_temp_end(temp)
    return len(early) + len(inside)
}
