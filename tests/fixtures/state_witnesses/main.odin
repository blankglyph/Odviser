package state_witnesses

Row :: struct { flag, value:int, next:^Row, values:[]int }
Other :: struct { value:int }
Holder :: struct { using row:Row }
global:Row

flag :: proc(p:^Row) { p.flag = 1 }
store :: proc(p:^Row) {
    p.flag = 2
    p.value += 3
    p.value *= 2
}
put :: proc(n:^int) { n^ = 9 }
pass :: proc(n:^int) { put(n) }
slot :: proc(p:^Row) -> ^int { return &p.value }
select_slot :: proc(p:^Row) { defer pass(slot(p)) }
other :: proc(p:^Other) { put(&p.value) }
leaf :: proc(p:^Row) {
    q := p
    store(q)
    pass(&q.value)
}
root :: proc(p:^Row) {
    p.flag = 3
    flag(p)
    leaf(p)
    select_slot(p)
}
both :: proc(p:^Row) { store(p); store(p.next) }
local :: proc(p:^Row) { q:=p^; both(&q) }
promoted :: proc(p:^Holder) { pass(&p.value) }
element :: proc(p:^Row) { put(&p.values[0]) }
recursive :: proc(p:^Row,n:int) {
    if n>0 { recursive(p,n-1) }
    p.value = 8
}

List :: struct { items:[dynamic]int }
push :: proc(p:^[dynamic]int) { append_elem(p,4) }
grow :: proc(p:^List) { push(&p.items) }
