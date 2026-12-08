package precision

import "core:mem"

zero_capacity :: proc() { _ = make([dynamic]int, 0, 0) }
empty_nonzero :: proc() { _ = non_zero_make([]int, 0) }
empty_many :: proc() { _ = make([^]int, 0) }
zero_element :: proc() { _ = make([]struct {}, 3) }
zero_fixed :: proc() { _ = new([0]int) }
positive :: proc() { _ = make([dynamic]int, 0, 3) }
unknown_length :: proc(n: int) { _ = make([]int, n) }
override :: proc(a: mem.Allocator) { _ = make([]u8, 0, a) }
first_append :: proc() {
    a := make([dynamic]int)
    append(&a, 2)
    delete(a)
}
stored_allocator :: proc() {
    a := make([dynamic]int, context.temp_allocator)
    append(&a, 4)
}
changed_context :: proc() {
    a := make([dynamic]int)
    context.allocator = context.temp_allocator
    reserve(&a, 8)
    delete(a)
}
no_growth :: proc() {
    a := make([dynamic]int)
    reserve(&a, 0)
    delete(a)
}

select_descriptor :: proc(flag: bool) {
    a := make([dynamic]int, context.allocator)
    if flag { a = make([dynamic]int, context.temp_allocator) }
    append(&a, 7)
}

reset_descriptor :: proc() {
    a := make([dynamic]int, context.temp_allocator)
    a = nil
    append(&a, 4)
    delete(a)
}

retire :: proc(ptr: ^int, count: int) {
    if count == 0 { free(ptr); return }
    retire(ptr, count-1)
}
zero_depth :: proc() { retire(new(int), 0) }
depth_three :: proc() { retire(new(int), 3) }
opaque_depth :: proc(n: int) { retire(new(int), n) }
conditional_retire :: proc(p: ^int, n: int, skip: bool) {
    if skip { return }
    if n == 0 { free(p); return }
    conditional_retire(p, n-1, skip)
}
maybe_skip :: proc(skip: bool) { conditional_retire(new(int), 2, skip) }
