package cleanup_depth

import "core:mem"

// The allocator passes through twelve calls before it is used.
level_12 :: proc(a: mem.Allocator) -> []u8 { return make([]u8, 12, a) }
level_11 :: proc(a: mem.Allocator) -> []u8 { return level_12(a) }
level_10 :: proc(a: mem.Allocator) -> []u8 { return level_11(a) }
level_9 :: proc(a: mem.Allocator) -> []u8 { return level_10(a) }
level_8 :: proc(a: mem.Allocator) -> []u8 { return level_9(a) }
level_7 :: proc(a: mem.Allocator) -> []u8 { return level_8(a) }
level_6 :: proc(a: mem.Allocator) -> []u8 { return level_7(a) }
level_5 :: proc(a: mem.Allocator) -> []u8 { return level_6(a) }
level_4 :: proc(a: mem.Allocator) -> []u8 { return level_5(a) }
level_3 :: proc(a: mem.Allocator) -> []u8 { return level_4(a) }
level_2 :: proc(a: mem.Allocator) -> []u8 { return level_3(a) }
level_1 :: proc(a: mem.Allocator) -> []u8 { return level_2(a) }

// Recursion re-enters the same procedure with the same allocator.
countdown :: proc(n: int, a: mem.Allocator) -> []u8 {
    if n == 0 { return make([]u8, 1, a) }
    return countdown(n - 1, a)
}

// Each level calls the next twice: 2^16 distinct call paths reach fan_16.
fan_16 :: proc(a: mem.Allocator) -> []u8 { return make([]u8, 16, a) }
fan_15 :: proc(a: mem.Allocator) -> []u8 { _ = fan_16(a); return fan_16(a) }
fan_14 :: proc(a: mem.Allocator) -> []u8 { _ = fan_15(a); return fan_15(a) }
fan_13 :: proc(a: mem.Allocator) -> []u8 { _ = fan_14(a); return fan_14(a) }
fan_12 :: proc(a: mem.Allocator) -> []u8 { _ = fan_13(a); return fan_13(a) }
fan_11 :: proc(a: mem.Allocator) -> []u8 { _ = fan_12(a); return fan_12(a) }
fan_10 :: proc(a: mem.Allocator) -> []u8 { _ = fan_11(a); return fan_11(a) }
fan_9 :: proc(a: mem.Allocator) -> []u8 { _ = fan_10(a); return fan_10(a) }
fan_8 :: proc(a: mem.Allocator) -> []u8 { _ = fan_9(a); return fan_9(a) }
fan_7 :: proc(a: mem.Allocator) -> []u8 { _ = fan_8(a); return fan_8(a) }
fan_6 :: proc(a: mem.Allocator) -> []u8 { _ = fan_7(a); return fan_7(a) }
fan_5 :: proc(a: mem.Allocator) -> []u8 { _ = fan_6(a); return fan_6(a) }
fan_4 :: proc(a: mem.Allocator) -> []u8 { _ = fan_5(a); return fan_5(a) }
fan_3 :: proc(a: mem.Allocator) -> []u8 { _ = fan_4(a); return fan_4(a) }
fan_2 :: proc(a: mem.Allocator) -> []u8 { _ = fan_3(a); return fan_3(a) }
fan_1 :: proc(a: mem.Allocator) -> []u8 { _ = fan_2(a); return fan_2(a) }

// Two levels of helpers. Only the call that passed the reset arena returns
// its memory.
wrap_inner :: proc(a: mem.Allocator) -> []u8 { return make([]u8, 2, a) }
wrap_outer :: proc(a: mem.Allocator) -> []u8 { return wrap_inner(a) }

run :: proc() {
    first, second: mem.Dynamic_Arena
    first_pool := mem.dynamic_arena_allocator(&first)
    second_pool := mem.dynamic_arena_allocator(&second)
    deep := level_1(first_pool)
    looped := countdown(3, first_pool)
    fanned := fan_1(first_pool)
    mine := wrap_outer(first_pool)
    theirs := wrap_outer(second_pool)
    mem.dynamic_arena_free_all(&first)
    _ = len(deep) + len(looped) + len(fanned) + len(mine) + len(theirs)
}
