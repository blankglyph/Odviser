package state_access

import m "model"

Row :: struct { value: int }
Table :: struct { rows: [8]Row, link: ^Row }
lo, hi: int
enabled: bool
data: rawptr

convert :: proc() {
    local := (^m.Row)(data)
    local.value = 1
    (^m.Row)(data).value += 2
    _ = (^m.Row)(data)
}

slice_rows :: proc(t: ^Table) {
    for &row in t.rows[lo:hi] { row.value = 3 }
    view := t.rows[lo:][:hi]
    view[0].value += 4
    t.rows[:hi][lo].value = 5
    for row in view { _ = row.value }
}

make_rows :: proc() {
    rows := make([]Row, hi)
    rows[lo].value = 6
    growing := make([dynamic]Row, hi)
    for &row in growing { row.value = 7 }
    lookup := make(map[int]^Row)
    lookup[lo].value = 8
    for _, item in lookup { item.value += 9 }
    delete(lookup)
    delete(growing)
    delete(rows)
}

choose :: proc(a, b: ^Row, first, second: []Row) {
    picked := a if enabled else b
    picked.value = 10
    (a if enabled else b).value = 11
    rows := first if enabled else second
    rows[lo].value = 12
}

destinations :: proc(a, b: ^Row, t: ^Table) {
    a.value, b.value = b.value, a.value
    copy := a^
    copy.value = 13
    t.link = b
    t^ = {}
    _ = copy
}

left, right: ^Row

choose_global :: proc() {
    (left if enabled else right).value = 14
    selected := left when #config(PICK_LEFT, false) else right
    selected.value = 15
}

make_pair :: proc() {
    rows, err := make([]Row, hi)
    if err != nil { return }
    rows[lo].value = 16
    delete(rows)
}

map_keys :: proc() {
    lookup := make(map[Row]^m.Row)
    for key, item in lookup { item.value = key.value }
    delete(lookup)
}

multi_pointer :: proc(ptr: rawptr) {
    rows := ([^]m.Row)(ptr)
    rows[0].value = 17
}
