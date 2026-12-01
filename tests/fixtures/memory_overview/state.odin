package memory_sample

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:strings"

State :: struct {
    arena:  virtual.Arena,
    lookup: map[string]int,
    names:  [dynamic]string,
    title:  string,
    cache:  string,
    label:  string,
}

// An omitted allocator parameter receives the caller's context allocator.
make_copy :: proc(text: string, allocator := context.allocator) -> string {
    return strings.clone(text, allocator)
}

// Returns heap memory without letting the caller choose an allocator.
build_label :: proc() -> string {
    return fmt.aprintf("label %d", 1)
}

// Passes memory through; it allocates nothing itself.
identity :: proc(text: string) -> string {
    return text
}

setup :: proc(state: ^State) {
    state.cache = make_copy("cached")
    state.label = identity(build_label())
    state.lookup = make(map[string]int, 8, virtual.arena_allocator(&state.arena))
}

teardown :: proc(state: ^State) {
    delete(state.cache)
    virtual.arena_destroy(&state.arena)
}

defaults_caller :: proc(arena: ^mem.Dynamic_Arena) {
    context.allocator = mem.dynamic_arena_allocator(arena)
    copied := make_copy("x")
    mem.dynamic_arena_free_all(arena)
    _ = len(copied)
}

zero_container :: proc() -> int {
    list: [dynamic]int
    append(&list, 1)
    return len(list)
}
