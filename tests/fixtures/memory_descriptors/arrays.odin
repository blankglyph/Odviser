package arrays

// Static analyzer input only. The stale accesses below must never execute.

Buffer :: distinct [dynamic]int

clear_alias :: proc(buffer: ^Buffer) {
    alias := buffer
    delete(buffer^)
    alias^ = nil
}

read_backing :: proc(buffer: ^Buffer) -> int {
    saved := buffer^[:]
    delete(buffer^)
    buffer^ = nil
    return saved[0]
}

write_element :: proc(buffer: ^Buffer) {
    delete(buffer^)
    buffer^[0] = 7
}

write_borrow :: proc(buffer: ^Buffer) {
    cell := &buffer^[0]
    raw := raw_data(buffer^)
    delete(buffer^)
    buffer^ = nil
    cell^ = 8
    raw[0] = 9
}

replace :: proc() {
    a := make([dynamic]int, 1)
    copy := a
    desc := &a
    delete(desc^)
    desc^ = make([dynamic]int, 1)
    a[0] = 10
    copy[0] = 11
    delete(a)
}

free_descriptor :: proc() {
    desc := new([dynamic]int)
    desc^ = make([dynamic]int, 1)
    delete(desc^)
    free(desc)
    desc^ = nil
}

Holder :: struct { values: Buffer }
Handle :: struct { ptr: ^Buffer }

clear_field_pointer :: proc() {
    e := make(Buffer, 1)
    h: Handle
    h.ptr = &e
    p := h.ptr
    view := p^[:]
    delete(h.ptr^)
    p^ = nil
    view[0] = 1
}

field_alias :: proc() {
    h: Holder
    h.values = make(Buffer, 1)
    desc := &h.values
    old := h.values
    delete(desc^)
    desc^ = make(Buffer, 1)
    h.values[0] = 1
    old[0] = 2
    delete(h.values)
}

release_only :: proc(buffer: ^Buffer) { delete(buffer^) }

renew :: proc(p: ^Buffer) {
    delete(p^)
    p^ = make(Buffer, 1)
}

caller_field_replace :: proc() {
    h: Holder
    h.values = make(Buffer, 1)
    saved := h.values
    renew(&h.values)
    h.values[0] = 2
    saved[0] = 3
    delete(h.values)
}

clear_if :: proc(a: ^Buffer, flag: bool) {
    delete(a^)
    if flag { a^ = nil }
}

caller_conditional_clear :: proc(flag: bool) {
    a := make(Buffer, 1)
    clear_if(&a, flag)
    delete(a)
}

caller_clear :: proc() {
    a := make(Buffer, 1)
    saved := a
    clear_alias(&a)
    delete(a)
    delete(a)
    append(&a, 2)
    a[0] = 4
    delete(a)
    _ = saved[0]
    delete(saved)
}

caller_indirect_clear :: proc() {
    a := make(Buffer, 1)
    saved := a[:]
    fn := clear_alias
    fn(&a)
    delete(a)
    _ = saved[0]
}

indirect_release :: proc() {
    a := make(Buffer, 1)
    fn := release_only
    fn(&a)
    _ = len(a)
    a[0] = 3
    a = nil
}

payload_survives :: proc() {
    list := make([dynamic]^int, 1)
    p := new(int)
    list[0] = p
    payload := list[0]
    delete(list)
    payload^ = 4
    free(payload)
}

release_backing_only :: proc() {
    p := new([dynamic]int)
    p^ = make([dynamic]int, 1)
    delete(p^)
    p^ = nil
}

release_descriptor_only :: proc() {
    p := new([dynamic]int)
    p^ = make([dynamic]int, 1)
    free(p)
}

conditional_release :: proc(flag: bool) {
    a := make(Buffer, 1)
    if flag { delete(a) }
    a[0] = 1
    if !flag { delete(a) }
    a = nil
}

Point :: struct { x: int }

field_of_element :: proc() {
    points := make([dynamic]Point, 1)
    point := &points[0]
    delete(points)
    point.x = 3
}

iterate_deleted :: proc() {
    a := make(Buffer, 1)
    delete(a)
    for item in a { _ = item }
}

choose_element :: proc(flag: bool) {
    a := make(Buffer, 1)
    b := make(Buffer, 1)
    selected := &a[0]
    if flag { selected = &b[0] }
    delete(a)
    selected^ = 5
    if flag { selected^ = 6 }
    delete(b)
}

peek :: proc(a: ^Buffer) -> int { return len(a^) }

defer_at_exits :: proc(values: []int) {
    a := make(Buffer, 1)
    defer delete(a)
    for value in values {
        if value == 0 { return }
        _ = peek(&a)
    }
}

defer_stale_access :: proc() {
    a := make(Buffer, 1)
    defer {
        delete(a)
        a[0] = 2
    }
}

exercise :: proc() {
    a := make(Buffer, 1)
    clear_alias(&a)
    b := make(Buffer, 1)
    _ = read_backing(&b)
    c := make(Buffer, 1)
    write_element(&c)
    d := make(Buffer, 1)
    write_borrow(&d)
}
