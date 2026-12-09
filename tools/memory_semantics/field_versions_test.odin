package memory_semantics

import "core:mem"
import "core:testing"

@test
field_version_identity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:Analysis
    analyze(t,&a,"tests/fixtures/memory_field_versions")
    check_cases(t,&a,[]Case{
        {"embedded","Released Unreleased","Unreleased"},
        {"replace","Unreleased Released","Unreleased"},
        {"separate_calls","Released Released",""},
        {"conditional","Possibly_Released",""},
    })
}
