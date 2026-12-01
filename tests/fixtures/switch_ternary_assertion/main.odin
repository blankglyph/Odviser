package switch_ternary_assertion

Variant :: union {int, string, bool}
Single :: union {int}
State :: enum {Ready, Busy}

choose :: proc(x: int) -> int { return x }
probe :: proc() -> bool { return true }
left :: proc() -> i32 { return 1 }
right :: proc() -> i32 { return 2 }
note :: proc(s: string) {}

ordinary :: proc(k: int) {
    outer: for {
        cases: switch x := choose(k); x {
        case: note("default")
        case choose(1), choose(2):
            defer note("done")
            fallthrough
        case 3..<6:
            if k == 4 { break cases }
            note("range")
        case 7: continue outer
        case 8: break
        }
        note("after switch")
        break
    }
    switch { case probe(): note("condition") }
}

types :: proc(p: ^Variant, boxed: any) {
    switch &item in p {
    case int: item += 1
    case string, bool: together := item
    case: other := item
    }
    switch _ in boxed { case int: note("unnamed") }
}

choices :: proc(test: bool, box: any) {
    picked := left() if probe() else right()
    nested := test ? 9 : (left() if probe() else 2)
    state: State = .Ready if test else .Busy
    checked := box.(int)
    got, ok := (box.(string))
    separate, tail := box.(int), true
    fallback := box.(int) or_else (1 if test else 2)
    one: Single
    inferred := one.?
    other: Variant
    hinted: bool = other.?
}

pair :: proc(box: any) -> (int, bool) { return box.(int) }

nested_routes :: proc(k: int, enabled: bool) {
    if enabled {
        switch k {
        case 1, 2: note("group")
        case 3:
        case 4: return
        case 5:
            if probe() { note("inner") }
        }
    }
    note("after")
}
