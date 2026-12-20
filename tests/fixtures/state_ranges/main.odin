package state_ranges

Row :: struct { value:int, ptr:^int, data:[]int }
Table :: struct { rows:[2]Row, live:[dynamic]Row, lookup:map[int]^Row }
escaped: ^Row

sum :: proc(rows:[]Row) -> int {
    total := 0
    for row, i in rows { total += row.value+i }
    return total
}
increment :: proc(rows:[]Row) { for &row in rows { row.value += 1 } }
replace :: proc(xs:[]int) { for &x in xs { x = 5 } }
restore :: proc(xs:[]int) { for &x in xs { old := x; x = 0; x = old } }
change :: proc(row:^Row) { row.value = 9 }
forward :: proc(rows:[]Row) { for &row in rows { change(&row) } }
local :: proc(rows:[]Row) { for row in rows { copy := row; change(&copy) } }
pointer :: proc(rows:[]^Row) { for row in rows { change(row) } }
shared :: proc(rows:[]Row) { for row in rows { row.data[0] += 1 } }
inside :: proc(rows:[]Row) { for row in rows { p := row.ptr; p^ = 11 } }
tail :: proc(rows:[]Row) { for &row in rows[1:] { n := &row.value; n^ = 3 } }
nested :: proc(groups:[][]Row) { for rows in groups { for &row in rows { row.value = 7 } } }
fixed :: proc(t:^Table) { for &row in t.rows { row.value = 8 } }
copied :: proc(t:^Table) { q := t^; for &row in q.rows { row.value = 4 } }
copied_ref :: proc(t:^Table) { q := t^; for &row in q.rows { row.ptr^ = 2 } }
growing :: proc(t:^Table) { q := t^; for &row in q.live { row.value = 6 } }
selected :: proc(a,b:[]Row, pick:bool) {
    rows := a
    if pick { rows = b }
    for &row in rows { row.value = 1 }
}
rebound :: proc(a,b:[]Row) {
    rows := a
    for &row in rows { rows = b; row.value += 1 }
}
save :: proc(rows:[]Row) { for &row in rows { escaped = &row } }
opaque :: proc(rows:[]Row, f:proc(^Row)) { for &row in rows { f(&row) } }
unmodeled :: proc(t:^Table) { for _, row in t.lookup { row.value = 9 } }
mixed :: proc(rows:[]Row, f:proc(^Row)) { for &row in rows { f(&row); row.value += 1 } }
later :: proc(rows:[]Row) { for &row in rows { defer row.value += 1 } }
sibling :: proc(rows:[]Row, other:[]Row) { for &row in rows { row.value = other[0].value } }
indirect_slice :: proc(xs:^[]int) { for &x in xs { x = 6 } }
through_local :: proc(xs:[]int) { view := xs; indirect_slice(&view) }
via_copy :: proc(t:^Table) { q := t^; for &row in q.rows[:] { change(&row) } }
choose :: proc(a,b:[]Row,pick:bool) { for &row in (a if pick else b) { row.value += 1 } }
late_view :: proc(t:^Table) {
    q: Table
    view := q.rows[:]
    for &row in view { q = t^; row.ptr^ = 15 }
}
late_fixed :: proc(t:^Table) {
    q: Table
    for &row in q.rows { q = t^; row.ptr^ = 16 }
}
replace_ptr :: proc(rows:[]^Row, other:^Row) { for &row in rows { row = other } }
targets: [1]^Row
publish :: proc(p:^Row) { for &row in targets { row = p } }
