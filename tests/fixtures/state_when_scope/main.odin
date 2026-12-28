package state_when_scope

do_write :: false
enabled :: true
Row :: struct { value: int }

store :: proc(p: ^int) { p^ = 4 }

// odviser:readonly p
local_setting :: proc(p: ^Row) {
    do_write :: true
    when do_write { p.value = 1 }
}

// odviser:readonly p
conditional_value :: proc(p: ^int) {
    local: int
    do_write :: true
    q := p when do_write else &local
    q^ = 2
}

// odviser:readonly p
local_callback :: proc(p: ^int) {
    when do_write {
        change :: proc(q: ^int) { q^ = 3 }
    } else {
        change :: proc(q: ^int) { _ = q^ }
    }
    change(p)
    do_write :: true
}

// odviser:readonly p
argument :: proc(p: ^int) {
    local: int
    do_write :: true
    store(p when do_write else &local)
}

// A constant initializer uses its declaration scope even in a nested procedure.
// odviser:readonly p
nested :: proc(p: ^int) {
    change :: proc(q: ^int) {
        enabled :: false
        when do_write && !enabled { q^ = 5 }
    }
    change(p)
    do_write :: enabled
}

// odviser:readonly p
target_setting :: proc(p: ^int) {
    do_write :: ODIN_OS == .Windows
    when do_write { p^ = 6 }
}

// odviser:readonly p
uncertain :: proc(p: ^int) {
    do_write :: size_of(int) == 8
    when do_write { p^ = 7 }
}

// odviser:readonly p
read_only :: proc(p: ^int) {
    {
        enabled :: false
        when enabled { p^ = 8 }
    }
    // These declarations never enter the block. Both package names apply.
    when false {
        enabled :: false
        do_write :: true
    }
    when !enabled || do_write { p^ = 9 }
    _ = p^
}
