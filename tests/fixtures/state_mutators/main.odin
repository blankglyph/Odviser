package state_mutators

Buffer :: struct { data:[dynamic]int, small:[dynamic; 4]int }
push :: proc(dst:^[dynamic]int) { append(dst, 7) }
wrapper :: proc(b:^Buffer) { push(&b.data) }
first :: proc(b:^Buffer) { ordered_remove(&b.data, 0) }
fast :: proc(b:^Buffer) { unordered_remove(&b.data, 0) }
drop :: proc(b:^Buffer) { remove_range(&b.data, 0, 1) }
reset :: proc(b:^Buffer) { clear(&b.data) }
named :: proc(b:^Buffer) { ordered_remove(index=0, array=&b.data) }
alias :: proc(b:^Buffer) { dst := &b.data; defer append(dst, 6) }
copy_header :: proc(b:^Buffer) { q := b^; clear(&q.data) }
copy_elements :: proc(b:^Buffer) { q := b^; ordered_remove(&q.data, 0) }
copy_forward :: proc(b:^Buffer) { q := b^; push(&q.data) }
copy_fixed :: proc(b:^Buffer) { q := b^; append(&q.small, 4) }
inline_data :: proc(b:^Buffer) { append(&b.small, 1) }
rows :: proc(buffers:[]Buffer) { for &b in buffers { clear(&b.data) } }
retain :: proc(dst:^[dynamic]^Buffer, b:^Buffer) { append(dst, b) }
shadow :: proc(dst:^[dynamic]int, append:proc(^[dynamic]int,int)) { append(dst, 1) }
observe :: proc(dst:^[dynamic]int) -> int { return len(dst) }
unsupported :: proc(dst:^map[int]int) { clear(dst) }
pick :: proc(a,b:^[dynamic]int, flag:bool) { append(a if flag else b, 5) }
sibling :: proc(a,b:^Buffer) { append(&a.data, len(b.data)) }
index :: proc(b:^[]Buffer) { clear(&b[0].data) }
index_copy :: proc(b:[]Buffer) { q := b; index(&q) }
