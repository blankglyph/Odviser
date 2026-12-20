package state_models

import s "core:slice"
import "core:bytes"
import "core:mem"
import "core:sync"

Box :: struct { fixed:[4]int, data:[]int, items:[dynamic]int, counter:int, lock:sync.Mutex }
transfer :: proc(dst,src:[]int) { copy(dst,src) }
named :: proc(dst,src:[]int) { copy(src=src,dst=dst) }
forward :: proc(b:^Box,src:[]int) { transfer(b.data,src) }
overlap :: proc(xs:[]int) { copy(xs[1:],xs[:3]) }
copy_ptrs :: proc(dst,src:[]^Box) { copy(dst,src) }
retain :: proc(dst:[]^Box,p:^Box) { s.fill(dst,p) }
same :: proc(a,b:[]int) -> bool { return s.equal(b=a,a=b) }
has :: proc(xs:[]int) -> bool { return s.contains(xs,2) }
search :: proc(xs:[]byte) -> int { return bytes.index_byte(xs,3) }
compare :: proc(a,b:[]byte) -> int { return mem.compare(a,b) }
clone :: proc(xs:[]int) { q:=s.clone(xs); q[0]=0; delete(q) }
shallow :: proc(xs:[]^Box) { q:=s.clone(xs); q[0].counter=1; delete(q) }
reverse :: proc(xs:[]int) { s.reverse(xs) }
sort :: proc(xs:[]int) { s.sort(xs) }
clear_data :: proc(b:^Box) { s.zero(b.data) }
fill :: proc(b:^Box) { s.fill(value=8,array=b.data[1:]) }
swap :: proc(a,b:[]int) { s.swap_between(a,b) }
local :: proc(b:^Box) { q:=b^; s.reverse(q.fixed[:]) }
shared :: proc(b:^Box) { q:=b^; s.reverse(q.data) }
view :: proc(b:^Box) -> []int { return b.data[1:] }
returned :: proc(b:^Box) { s.reverse(view(b)) }
delayed :: proc(b:^Box) { q:=b.data; defer s.swap(q,0,1) }
increment :: proc(p:^int) -> int { p^+=1; return p^ }
nested :: proc(xs:[]int,p:^int) { s.fill(xs,increment(p)) }
callback :: proc(xs:[]int,less:proc(a,b:int)->bool) { s.sort_by(xs,less) }
shadow :: proc(dst,src:[]int,copy:proc(a,b:[]int)) { copy(dst,src) }
shadow_pkg :: proc(xs:[]int,s:struct{ reverse:proc([]int) }) { s.reverse(xs) }
raw :: proc(p:^int) { mem.zero(p,size_of(int)) }
push :: proc(dst:^[dynamic]int) { append_elem(dst,9) }
grow :: proc(b:^Box) { resize(&b.items,3) }
capacity :: proc(b:^Box) { reserve(capacity=16,array=&b.items) }
read :: proc(p:^int) -> int { return sync.atomic_load(p) }
write :: proc(b:^Box) { sync.atomic_store(&b.counter,4) }
increment_atomic :: proc(p:^int) { sync.atomic_add(p,2) }
load_ptr :: proc(p:^^Box) -> ^Box { return sync.atomic_load(p) }
guard :: proc(b:^Box) { sync.mutex_lock(&b.lock); defer sync.mutex_unlock(&b.lock) }
