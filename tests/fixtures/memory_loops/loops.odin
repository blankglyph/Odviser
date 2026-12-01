package loops

// Static analyzer input. The stale access and deliberately dropped allocations
// are inspected as Odin syntax and never executed.
leak_each :: proc() {
    for i in 0..<3 {
        p := new(int)
        p^ = i
    }
}
last_only :: proc() {
    p: ^int
    for i := 0; i < 3; i += 1 { p = new(int) }
    free(p)
}
balanced :: proc() {
    for i in 0..=2 {
        p := new(int)
        p^ = i
        defer free(p)
    }
}
reset_each :: proc() {
    for i in 0..<3 {
        scratch := new(int, context.temp_allocator)
        scratch^ = i
        free_all(context.temp_allocator)
    }
}
next_use :: proc() {
    p := new(int)
    for i in 0..<2 {
        p^ = i
        if i == 0 { free(p) }
    }
}
carry :: proc() {
    p: ^int
    for i in 0..<3 {
        if i == 0 { p = new(int) }
        p^ = i
    }
    free(p)
}
zero_one :: proc() {
    n := 0
    for i in 0..<n { lost := new(int); _ = lost }
    for i := 0; i < 1; i += 1 { once := new(int); free(once) }
}
exit_order :: proc() {
    for i := 0; i < 8; i += 1 {
        p := new(int)
        defer free(p)
        if i == 0 { continue }
        if i == 1 { break }
        unreachable := new(int)
        _ = unreachable
    }
    after := new(int)
    free(after)
}
return_order :: proc() {
    outside := new(int)
    defer free(outside)
    for i in 0..<4 {
        inside := new(int)
        defer free(inside)
        if i == 1 { return }
    }
    unreachable := new(int)
    _ = unreachable
}
unknown_count :: proc(xs: []int) {
    p := new(int)
    for x in xs { p^ = x; free(p) }
}
unknown_last :: proc(xs: []int) {
    p: ^int
    for _ in xs { p = new(int) }
    free(p)
}
large :: proc() {
    for i in 0..<1_000_000 {
        p := new(int)
        defer free(p)
    }
}
forever :: proc() {
    for {
        p := new(int)
        free(p)
    }
    unreachable := new(int)
    _ = unreachable
}

changing_bound :: proc() {
    limit := 3
    for i in 0..<limit {
        p := new(int)
        defer free(p)
        limit = 1
    }
}
fixed_array :: proc(values: [2]int) {
    for _ in values { p := new(int); free(p) }
}
late_stale :: proc() {
    p := new(int)
    for i in 0..<1_000_000 {
        if i >= 100 {
            p^ = i
            free(p)
        }
    }
}
continue_stale :: proc() {
    p := new(int)
    for i := 0; i < 2; i += 1 {
        if i == 0 { free(p); continue }
        p^ = i
    }
}
retained_alias :: proc() {
    p, saved: ^int
    for i in 0..<2 {
        p = new(int)
        if i == 0 { saved = p }
    }
    free(saved)
    free(p)
}

only_first :: proc() {
    xs := make([dynamic]^int)
    append(&xs, new(int))
    append(&xs, new(int))
    for p,i in xs { if i == 0 { free(p) } }
    delete(xs)
}

conditional_count :: proc(flag: bool) {
    n := 1 if flag else 0
    for i in 0..<n { p := new(int); free(p) }
}

merged_exit :: proc(xs: []int) {
    original := new(int)
    p := original
    for _ in xs {
        p = new(int)
        free(p)
        break
    }
    p^ = 1
    free(original)
}
