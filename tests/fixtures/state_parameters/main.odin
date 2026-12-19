#+feature using-stmt
package state_parameters

Cell :: struct { value: int }
Wrapper :: struct { using cell: Cell, items: []Cell, link: ^Cell }
Cell_Ptr :: ^Cell
Ints :: []int

compare :: proc(a, b: ^Cell) -> bool { return a == b || b == nil }
bare :: proc(p: ^Cell) { _ = p }
address :: proc(p: ^Cell) { _ = &p.value }
read :: proc(p: ^int, xs: []int) -> int { return p^ + xs[0] + len(xs) }
scalar :: proc(n: int, p: ^Cell) -> int { return n + p.value }
tuple :: proc(flag: bool, a, b, c: ^Cell) {
    if flag { a.value, b.value = b.value, c.value }
}
store :: proc(x: ^int, y: ^int) { x^ = y^ }
replace :: proc(w: ^Wrapper) { w^ = {} }
inc :: proc(w: ^Wrapper) { w.link^.value += 1 }
promoted :: proc(w: ^Wrapper) { w.value = 0 }
implicit :: proc(using w: ^Wrapper) { value = 3 }
later :: proc(w: ^Wrapper) { defer w.items[1].value = 0 }
slice_store :: proc(xs: Ints) { xs[1:][0] = 2 }
alias_type :: proc(p: Cell_Ptr) { p.value = 3 }
shadow :: proc(p: ^Cell) {
    {
        p: Cell
        p.value = 2
    }
    _ = p.value
}
select_target :: proc(a, b: ^Cell) {
    when #config(LEFT, false) { a.value = 0 } else { b.value = 0 }
}
keep :: proc(p: ^Cell) -> ^Cell { return p }
forward :: proc(p, q: ^Cell) { _ = keep(p); _ = q.value }
take :: proc(p: ^Cell, dst: ^Wrapper) { dst.link = p }
through_address :: proc(p: ^Cell) { store(&p.value, &p.value) }
mixed :: proc(p: ^Cell) { p.value = 1; _ = keep(p) }
