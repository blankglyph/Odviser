package operator_source

calculate :: proc(a, b: i32, count: u32, x, y: f32, flag: bool, left, right: string) -> (i32, bool, f32) {
    shifted := (a + b) << count
    negative := -shifted
    positive := +b
    complemented := ~a
    inverted := !flag
    different := left != right && inverted
    bounded := clamp(x + y, f32(0), f32(1))
    return negative + positive + complemented, different, bounded
}

main :: proc() {}

Stage :: enum { Ready, Running }
Stages :: bit_set[Stage]
lookup_stage :: proc() -> (Stage, bool) { return .Running, false }

project_conditions :: proc(stage: Stage, allowed: Stages, table: map[Stage]int,
                          first, second, third: proc() -> bool,
                          number: proc() -> int, accept: proc(Stage)) -> bool {
    selected: Stage = .Ready
    fallback := lookup_stage() or_else .Ready
    same := .Running == stage
    included := .Ready in allowed
    index := table[.Running]
    sum := number() + number()
    accept(.Ready)
    result := first() && (second() || third())
    return result
}

contextual :: proc(x: f32, a: i32) -> (f32, bool, i32) {
    literal_left: f32 = 1.0 + x
    integer_left: f32 = 2 + x
    literal_right := x + 1.0
    nested_left: f32 = (1.0 + 2.0) + x
    negative_literal: f32 = -1.0
    exponent_literal: f32 = -1e3
    builtin_abs: f32 = abs(-1.0)
    builtin_min := min(0.0, x)
    builtin_max := max(x, 1.0)
    builtin_clamp := clamp(x, 0.0, 1.0)
    builtin_clamp_last := clamp(0.5, x, 1.0)
    builtin_clamp_literals: f32 = clamp(0.5, 0.0, 1.0)
    nested_builtin := 1.0 + min(x, 2.0)
    comparison := 1.0 < x
    integer_literal_left := 2 + a
    shifted_literal: i32 = 1 << u32(2)
    return literal_left + integer_left + literal_right + nested_left + negative_literal + exponent_literal + builtin_abs + builtin_min + builtin_max + builtin_clamp + builtin_clamp_last + builtin_clamp_literals + nested_builtin, comparison, integer_literal_left + shifted_literal
}
