package state_calls

Cell :: struct { value:int, data:[]int, next:^Cell, fixed:[2]int }
Box :: struct { inner:Cell }

set :: proc(n:^int) { n^ = 11 }
write :: proc(p:^Cell) { p.value += 1 }
read :: proc(p:^Cell) -> int { return p.value }
selected :: proc(a:^Cell, amount:=1, b:^Cell=nil) { if b != nil { b.value = a.value+amount } }
named :: proc(first,second:^Cell) { selected(b=first, a=second) }
defaulted :: proc(p:^Cell) { selected(p) }
pick :: proc(a,b:^Cell,flag:bool) { write(a if flag else b) }

left :: proc(p:^Cell) { q := p; write(q) }
right :: proc(p:^Cell) { write(p) }
diamond :: proc(p:^Cell) { right(p); left(p) }
shorter :: proc(p:^Cell) { diamond(p); write(p) }
depth :: proc(p:^Box) { left(&p.inner) }
address :: proc(p:^Cell) { q := p; n := &q.value; set(n) }
pass :: proc(v:^int) { set(v) }
field :: proc(p:^Cell) { defer pass(&p.value) }
element :: proc(xs:[]int) { xs[0] = 13 }
slice_call :: proc(p:^Cell) { element(p.data[1:]) }
array_call :: proc(p:^Cell) { element(p.fixed[:]) }
array_alias :: proc(p:^Cell) { a := p.fixed[:]; a[0] = 5 }
copy_array :: proc(p:^Cell) { q := p^; array_call(&q); array_alias(&q); element(q.fixed[:][:]) }
copy_slice :: proc(p:^Cell) { q := p^; slice_call(&q) }
both :: proc(p:^Cell) { write(p); element(p.data) }
copy_slot :: proc(p:^Cell) { q := p^; write(&q) }
copy_deep :: proc(p:^Cell) { q := p^; both(&q) }
copy_alias :: proc(p:^Cell) { q := p^; x := &q; both(x) }
next :: proc(p:^Cell) { write(p.next) }
nested :: proc(p:^Cell) { next(p.next) }

pure_a :: proc(p:^Cell, n:int) { if n>0 { pure_b(p,n-1) } }
pure_b :: proc(p:^Cell, n:int) { _ = read(p); pure_a(p,n) }
cycle_a :: proc(p:^Cell, n:int) { if n>0 { cycle_b(p,n-1) } }
cycle_b :: proc(p:^Cell, n:int) { cycle_a(p,n); write(p) }
self :: proc(p:^Cell,n:int) { if n>0 { self(p,n-1) } }
opaque :: proc(p:^Cell, f:proc(^Cell)) { f(p) }
unknown_a :: proc(p:^Cell, n:int) { if n>0 { unknown_b(p,n-1) } }
unknown_b :: proc(p:^Cell, n:int) { unknown_a(p,n); opaque(p,write) }
mixed :: proc(p:^Cell) { write(p); opaque(p,read_void); p.value = 1 }
read_void :: proc(p:^Cell) { _ = read(p) }
shadow :: proc(p:^Cell, read:proc(^Cell)) { read(p) }
consume :: proc(x:int) { _ = x }
inner_read :: proc(p:^Cell) { consume(read(p)) }
bound :: proc(p:^Cell) { when #config(WRITES, false) { write(p) } else { read_void(p) } }
