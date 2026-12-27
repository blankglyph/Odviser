package state_alias_control_flow

Row :: struct { primary, secondary: int }

// odviser:readonly p
target_alias :: proc(p: ^Row) {
    when size_of(int) == 8 {
        q := &p.primary
    } else {
        q := &p.secondary
    }
    q^ = 42
}

// Declaration order and position in a tuple can differ between arms.
target_pair :: proc(a, b: ^int) {
    when size_of(int) == 8 {
        x, y := a, b
    } else {
        y, x := a, b
    }
    x^ = y^ + 1
}

target_replaced :: proc(p: ^int) {
    local: int
    when size_of(int) == 8 { q := p } else { q := &local }
    q = &local
    q^ = 1
}

// odviser:readonly p
deferred_assignment :: proc(p: ^int) {
    local: int
    q := &local
    {
        defer q = p
        q = &local
    }
    q^ = 42
}

// odviser:readonly p
before_exit :: proc(p: ^int) {
    local: int
    q := &local
    defer q = p
    defer q^ = 1
    q^ = 2
}

deferred_order :: proc(a, b: ^int) {
    local: int
    q := &local
    {
        defer q = a
        defer q = b
        q = &local
    }
    q^ = 3
}

deferred_tuple :: proc(p: ^int) {
    local: int
    q, r := &local, &local
    {
        defer q, r = r, q
        r = p
    }
    q^ = 4
}

deferred_break :: proc(p: ^int, pick: bool) {
    local: int
    q := &local
    for _ in 0..<1 {
        if pick { defer q = p; break }
        q = &local
    }
    q^ = 5
}

deferred_continue :: proc(p: ^int, pick: bool) {
    local: int
    q := &local
    for _ in 0..<1 {
        if pick { defer q = p; continue }
        q = &local
    }
    q^ = 7
}

deferred_return :: proc(p: ^int, pick: bool) {
    local: int
    q := &local
    if pick { defer q = p; return }
    q^ = 8
}

deferred_nested :: proc(p: ^int) {
    local: int
    q := &local
    {
        defer {
            defer q = p
            q = &local
        }
    }
    q^ = 6
}
