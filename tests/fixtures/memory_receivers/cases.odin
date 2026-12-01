package memory_receivers

import "core:strings"
import mailbox "core:sync/chan"

Cell :: struct { text: string }
Inner :: struct { cell: Cell, link: ^Cell }
Outer :: struct { inner: Inner }

borrow :: proc(x: ^Outer) -> ^Outer { return x }
wrap :: proc(x: ^Outer) -> ^Outer { return borrow(x) }
left_caller :: proc(x: ^Outer) -> ^Outer { return wrap(x) }
right_caller :: proc(x: ^Outer) -> ^Outer { return wrap(x) }

two_receivers :: proc() {
    a, b: Outer
    first := left_caller(&a)
    second := right_caller(&b)
    first.inner.cell.text = strings.clone("first caller")
    second.inner.cell.text = strings.clone("second caller")
    delete(a.inner.cell.text)
}

copy_nested :: proc() {
    shared: Cell
    original := Outer{inner=Inner{link=&shared}}
    original.inner.cell.text = strings.clone("before copy")
    copied := original
    copied.inner.cell.text = strings.clone("copy replacement")
    copied.inner.link.text = strings.clone("shared pointer")
    delete(original.inner.cell.text)
    delete(original.inner.link.text)
}

External :: struct { text: string }
a, b: External

unknown_write :: proc(receiver: ^External) {
    a.text = strings.clone("known a")
    b.text = strings.clone("known b")
    receiver.text = strings.clone("unknown target")
    delete(a.text)
    delete(b.text)
}

known_write :: proc() {
    a, b: Cell
    a.text = strings.clone("known old")
    a.text = strings.clone("known replacement")
    b.text = strings.clone("known other")
    delete(a.text)
}

COUNT :: 2
array_members :: proc() {
    cells: [COUNT]Cell
    cells[0].text = strings.clone("zero")
    cells[1].text = strings.clone("one")
    delete(cells[0].text)
}

set_text :: proc(c: ^Cell, s: string) { c.text = s }
call_set_a :: proc(c: ^Cell) { set_text(c, strings.clone("set a")) }
call_set_b :: proc(c: ^Cell) { set_text(c, strings.clone("set b")) }
same_helper :: proc() {
    x, y: Cell
    call_set_a(&x)
    call_set_b(&y)
    delete(x.text)
}

arr_copy :: proc() {
    cells: [COUNT]Cell
    cells[0].text = strings.clone("array snapshot")
    snapshot := cells
    alias := &cells[0]
    alias.text = strings.clone("after snapshot")
    delete(snapshot[0].text)
}

message_copy :: proc(messages: mailbox.Chan(Outer)) {
    msg, _ := mailbox.try_recv(messages)
    msg.inner.cell.text = strings.clone("local message")
    other := msg
    other.inner.cell.text = strings.clone("other message")
    delete(msg.inner.cell.text)
}

Choice :: struct { text: string }
known_slot: Choice
write_choice :: proc(p: ^Choice, s: string) { p.text = s }
mixed_inputs :: proc(opaque: ^Choice) {
    write_choice(&known_slot, strings.clone("specific argument"))
    delete(known_slot.text)
    write_choice(opaque, strings.clone("opaque argument"))
    delete(known_slot.text)
}

runtime_index :: proc(i: int) {
    cells: [2]Cell
    cells[0].text = strings.clone("runtime zero")
    cells[1].text = strings.clone("runtime one")
    delete(cells[i].text)
}

array_literal :: proc() {
    cells := [2]Cell{{text=strings.clone("literal member")}, {}}
    saved := &cells[0]
    cells = {}
    saved.text = strings.clone("reset array member")
    delete(cells[0].text)
}

make_outer :: proc(link: ^Cell) -> Outer {
    return Outer{inner=Inner{link=link}}
}

returned_records :: proc() {
    shared: Cell
    x := make_outer(&shared)
    y := make_outer(&shared)
    x.inner.cell.text = strings.clone("returned x")
    y.inner.cell.text = strings.clone("returned y")
    x.inner.link.text = strings.clone("returned shared pointer")
    delete(y.inner.link.text)
    delete(x.inner.cell.text)
}

factory_distinct_members :: proc() {
    a,b: Cell
    x := make_outer(&a)
    y := make_outer(&b)
    x.inner.link.text = strings.clone("p first")
    y.inner.link.text = strings.clone("p second")
    delete(a.text)
}
