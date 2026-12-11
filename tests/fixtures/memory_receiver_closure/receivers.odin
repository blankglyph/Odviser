package receiver_closure

Cell :: struct { value: ^int }

read :: proc(p: ^Cell) -> ^int { return p.value }
relay :: proc(p: ^Cell) -> ^int { return read(p) }
outside :: proc(p: ^Cell) -> ^int { return relay(p) }
closed :: proc(p: ^Cell) -> ^int { return p.value }
known :: proc() {
    a := Cell{value = new(int)}
    b := Cell{value = new(int)}
    free(relay(&a))
    free(closed(&b))
}

Other :: struct { value: ^int }
unrelated :: proc() {
    o := Other{value = new(int)}
    free(o.value)
}
