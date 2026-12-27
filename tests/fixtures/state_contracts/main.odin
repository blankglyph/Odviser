package state_contracts

Row :: struct { value:int, data:[]int }
read :: proc(p:^Row) -> int { return p.value }
store :: proc(n:^int) { n^ += 1 }
relay :: proc(r:^Row) { q:=r; store(&q.value) }

// Only the second input is mutated.
// odviser:readonly a, b
pair :: proc(a,b:^Row) { b.value = read(a) }

// odviser:readonly r
indirect :: proc(r:^Row) { relay(r) }

// odviser:readonly r
unknown :: proc(r:^Row,f:proc(^Row)) { f(r) }

// odviser:readonly xs
slices :: proc(xs:[]int) { copy(xs,[]int{1}) }

// odviser:readonly p
borrow :: proc(p:^Row) -> ^int { return &p.value }

// odviser:readonly p
caller :: proc(p:^Row) { borrow(p)^ = 3 }

// odviser:readonly p
mixed :: proc(p:^Row,f:proc(^Row)) { p.value += 1; f(p) }

// odviser:readonly p
@(private)
copied :: proc(p:^Row) { q:=p^; q.value += 1 }

// odviser:readonly p
guarded :: proc(p:^Row) { when ODIN_OS == .Windows { p.value = 2 } else { _ = p.value } }

mutating_caller :: proc(p:^Row) { indirect(p) }
opaque_caller :: proc(p:^Row,f:proc(^Row)) { unknown(p,f) }
