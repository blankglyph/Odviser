package semantics

// Only the explicit allowlist in tools/memory_semantics runs under a tracker.
// In particular, never call the invalid frees with a normal heap allocator.
conditional :: proc(x: bool) {
    p := new(int)
    q := p if x else nil
    free(q)
}

choose :: proc(x: bool) {
    p := new(int)
    q := new(int)
    free(p if x else q)
}

interior :: proc() {
    a := make([]int, 4)
    delete(a[1:])
}

full_view :: proc() {
    a := make([]int, 4)
    delete(a[:])
}

literal :: proc() {
    a := [2]^int{new(int), new(int)}
    free(a[0])
    free(a[1])
}

repeat_index :: proc() {
    a := [2]^int{new(int), new(int)}
    free(a[0])
    free(a[0])
}

assigned :: proc() {
    a: [2]^int
    a[0] = new(int)
    a[1] = new(int)
    free(a[0])
    free(a[1])
}

nonzero :: proc() { _ = non_zero_make([]int, 4) }
nonzero_clean :: proc() { a := non_zero_make([]int, 4); delete(a) }
positive :: proc() { _ = make([]int, 4) }
empty_slice :: proc() { _ = make([]int, 0) }
empty_array :: proc() { _ = make([dynamic]int) }
empty_object :: proc() { _ = new(struct {}) }
capacity :: proc() { _ = make([dynamic]int, 0, 8) }

map_keys :: proc() {
    m := make(map[int]^int)
    m[1] = new(int)
    m[2] = new(int)
    free(m[2])
    free(m[1])
    delete(m)
}

elements :: proc() {
    a := make([dynamic]^int, 0, 2)
    append(&a, new(int))
    free(a[0])
    delete(a)
}

view_before :: proc() {
    a := make([dynamic]int, 2)
    s := a[:]
    _ = s[0]
    delete(a)
}

view_after :: proc() {
    a := make([dynamic]int, 2)
    s := a[:]
    delete(a)
    _ = s[0]
}
