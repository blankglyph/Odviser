package branches

make_value :: proc() -> ^int { return new(int) }

held: ^int

choose :: proc(enabled, release_it: bool) {
    if enabled {
        p := make_value()
        if release_it {
            free(p)
        } else {
            held = p
        }
    }
}

discard :: proc(release_it: bool) {
    p := make_value()
    if release_it {
        free(p)
    } else {
        _ = p^
    }
}

always_free :: proc() {
    p := make_value()
    free(p)
}

early_return :: proc(keep: bool) {
    p := make_value()
    if keep {
        held = p
        return
    }
    free(p)
}

many_visits :: proc(n: int) {
    for i := 0; i < n; i += 1 {
        p := new(int)
        free(p)
    }
}
