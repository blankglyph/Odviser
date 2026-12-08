package repairs

// Invalid operations here run only with the rejecting tracker in memory_semantics.
reverse :: proc(x: bool) {
    p := new(int)
    free(nil if x else p)
}
nested :: proc(x, y: bool) {
    p := new(int)
    a := p if x else nil
    free(a if y else nil)
}
complementary :: proc(x: bool) {
    p := new(int)
    free(p if x else nil)
    free(nil if x else p)
}
same_operand :: proc(x: bool) {
    p := new(int)
    free(p if x else p)
}
born_selected :: proc(x: bool) {
    p := new(int) if x else nil
    free(p)
}
select_free :: proc(p: ^int, x: bool) { free(p if x else nil) }
selected :: proc() { p := new(int); select_free(p, true) }
skipped :: proc() { p := new(int); select_free(p, false) }

optional :: proc(p: ^int, flag: bool) -> ^int { return p if flag else nil }
returned_yes :: proc() { p := new(int); free(optional(p, true)) }
returned_no :: proc() { p := new(int); free(optional(p, false)) }
returned_maybe :: proc(flag: bool) { p := new(int); free(optional(p, flag)) }
statement_choice :: proc(flag: bool) {
    p := new(int)
    q := p
    if flag { q = nil }
    free(q)
}
mixed_view :: proc(flag: bool) {
    a := make([]int, 4)
    b := a
    if flag { b = a[1:] }
    delete(b)
}
tail :: proc(a: []int) -> []int { return a[1:] }
via_return :: proc() { a := make([]int, 4); delete(tail(a)) }
base :: proc(a: []int) -> []int { return a[:] }
via_base :: proc() { a := make([]int, 4); delete(base(a)) }
via_argument :: proc() { a := make([]int, 4); delete(base(a[1:])) }
shifted_alias :: proc() {
    a := make([]int, 5)
    b := a[1:]
    c := b[:]
    delete(c)
    a[0] = 1
}
unknown_offset :: proc(i: int) {
    a := make([]int, 4)
    delete(a[i:])
}
zero_offset :: proc() { a := make([]int, 4); delete(a[0:]) }
short_prefix :: proc() { a := make([]int, 4); delete(a[:2]) }
shift_then_free :: proc() {
    a := make([]int, 4)
    delete(a[1:])
    delete(a)
}
shift_pointer :: proc() {
    a := make([]int, 4)
    free(raw_data(a[1:]))
}
release_view :: proc(a: []int) { delete(a) }
via_view :: proc() { a := make([]int, 4); release_view(a[1:]) }

keyed :: proc() {
    a := [2]^int{1=new(int), 0=new(int)}
    free(a[1]); free(a[1])
}
copied :: proc() {
    a := [2]^int{new(int), new(int)}
    b := a
    b[0] = new(int)
    free(b[0]); free(a[0]); free(b[1])
}
assigned_twice :: proc() {
    a: [2]^int
    a[0] = new(int); a[1] = new(int)
    free(a[0]); free(a[0])
}
duplicated :: proc() {
    p := new(int)
    a := [2]^int{p, p}
    free(a[0]); free(a[1])
}
unknown_slot :: proc(i: int) {
    a := [2]^int{new(int), new(int)}
    free(a[i])
}
sparse :: proc() {
    a := [32]^int{0=new(int), 31=new(int)}
    free(a[31]); free(a[0])
}
inferred :: proc() {
    a := [?]^int{new(int), new(int)}
    free(a[0]); free(a[1])
}
shadowed :: proc() {
    non_zero_make := proc() -> int { return 4 }
    _ = non_zero_make()
}
nonzero_array :: proc() {
    a := non_zero_make([dynamic]int, 2, 4, context.allocator)
    defer delete(a)
}
nonzero_many :: proc() {
    a := non_zero_make([^]int, 4, context.allocator)
    free(a)
}
nonzero_temp :: proc() { _ = non_zero_make([]int, 4, allocator=context.temp_allocator) }

