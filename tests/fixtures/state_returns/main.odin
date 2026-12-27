package state_returns

Node :: struct { value:int, link:^Node, data:[]int, fixed:[2]int }
Box :: struct { child:Node }
saved:^Node

observe :: proc(p:^Node) -> int { q:=identity(p); return q.value }
modify :: proc(p:^Node) { q:=identity(p); q.value+=1 }
chain :: proc(p:^Node) { wrap(p).value=7 }
pass :: proc(p:^Node) { set(field(next(p))) }
separate :: proc(a,b:^Node) { x:=identity(a); y:=identity(b); x.value=y.value }
replace :: proc(a,b:^Node) { x:=identity(a); x=identity(b); x.value=8 }
forward :: proc(p:^Node) -> ^int { return field(identity(p)) }
via_address :: proc(p:^Node) { forward(p)^=9 }
wrap :: proc(p:^Node) -> ^Node { q:=identity(p); return q }
identity :: proc(p:^Node) -> ^Node { return p }
next :: proc(p:^Node) -> ^Node { return p.link }
field :: proc(p:^Node) -> ^int { q:=p; return &q.value }
set :: proc(x:^int) { x^=11 }
view :: proc(p:^Node) -> []int { return p.data[1:] }
tail :: proc(xs:[]int) -> []int { return xs[1:] }
element :: proc(xs:[]int) -> ^int { return &xs[0] }
subslice :: proc(p:^Node) { xs:=tail(view(p)); xs[0]+=1 }
element_write :: proc(p:^Node) { element(view(p))^=12 }
range_write :: proc(xs:[]int) { for &x in tail(xs) { x+=1 } }
choose :: proc(a,b:^Node,flag:bool) -> ^Node { return a if flag else b }
branch :: proc(a,b:^Node,flag:bool) { q:=choose(b=a,flag=flag,a=b); defer q.value+=1 }
split :: proc(a,b:^Node) -> (^Node,^Node) { return a,b }
swap :: proc(a,b:^Node) -> (^Node,^Node) { return split(b,a) }
first :: proc(a,b:^Node) { q,_:=swap(a,b); q.value=13 }
second :: proc(a,b:^Node) { q:=a; _,q=split(q,b); q.value=14 }
discard :: proc(p:^Node) { _=identity(p) }
child :: proc(p:^Box) -> ^Node { return &p.child }
write_child :: proc(p:^Box) { child(p).value=15 }
copy_child :: proc(p:^Box) { q:=p^; write_child(&q) }
local :: proc(p:^Node) { q:=p^; identity(&q).value=16; set(field(&q)) }
shared :: proc(p:^Node) { q:=p^; next(&q).value=17 }
local_slice :: proc(p:^Node) { q:=p^; tail(q.fixed[:])[0]=18 }
shared_slice :: proc(p:^Node) { q:=p^; view(&q)[0]=19 }
publish :: proc(p:^Node) { saved=identity(p) }
store_second :: proc(a,b:^Node) { _,saved=split(a,b) }
opaque :: proc(p:^Node,cb:proc(^Node)) { cb(identity(p)) }
unresolved :: proc(p:^Node,identity:proc(^Node)->^Node) { identity(p).value=20 }
mixed :: proc(p:^Node) -> ^Node { p.value+=1; return p }
mixed_call :: proc(p:^Node) { _=mixed(p) }
escape :: proc(p:^Node) -> ^Node { saved=p; return p }
escape_call :: proc(p:^Node) { escape(p).value=21 }
recur :: proc(p:^Node,n:int) -> ^Node { if n>0 { return recur(p,n-1) }; return p }
cycle :: proc(p:^Node) { recur(p,3).value=22 }
descend :: proc(p:^Node,n:int) -> ^Node { if n>0 { return descend(p.link,n-1) }; return p }
deep :: proc(p:^Node) { _=descend(p,2) }
named :: proc(p:^Node) -> (out:^Node) { defer out.value=23; return p }
named_call :: proc(p:^Node) { _=named(p) }
