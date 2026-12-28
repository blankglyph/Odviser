package state_when_names

Row :: struct { value: int }
Config :: struct($flag: bool) {}
do_write :: false

// odviser:readonly p
generic_input :: proc(p: ^Row, $do_write: bool) {
    when do_write { p.value = 45 }
}

// odviser:readonly p
local_boolean :: proc(p: ^Row) {
    false :: true
    when false { p.value = 42 }
}

// odviser:readonly p
nested :: proc(p: ^Row, cfg: Config($do_write)) {
    change :: proc(q: ^Row) {
        when do_write { q.value = 47 }
    }
    change(p)
}

// odviser:readonly p
read_only :: proc(p: ^Row) {
    true :: false
    when true { p.value = 99 }
    _ = p.value
}
