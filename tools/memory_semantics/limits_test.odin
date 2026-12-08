package memory_semantics

import "core:mem"
import "core:testing"
import e "../../src/engine"

// C1. A fresh predicate must not turn into a definite answer when the
// decision table saturates. Previously interned identities must survive.
// The concrete boundary is an implementation probe, not an accuracy target.
@test
condition_saturation :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c: e.Cleanup_Conditions
    first := e.cleanup_decision(&c, 1, e.GUARD_FALSE, e.GUARD_TRUE)
    for id in 2..=100_000 {
        _ = e.cleanup_decision(&c, id, e.GUARD_FALSE, e.GUARD_TRUE)
    }
    testing.expect(t, !c.limited && len(c.nodes) == 100_000)
    fresh := e.cleanup_decision(&c, 100_001, e.GUARD_FALSE, e.GUARD_TRUE)
    testing.expect(t, c.limited && fresh == e.GUARD_UNKNOWN)
    testing.expect_value(t, e.cleanup_decision(&c, 1, e.GUARD_FALSE, e.GUARD_TRUE), first)
    testing.expect_value(t, e.cleanup_and(&c, fresh, e.GUARD_TRUE), e.GUARD_UNKNOWN)
    testing.expect_value(t, e.cleanup_and(&c, fresh, e.GUARD_FALSE), e.GUARD_FALSE)
}
