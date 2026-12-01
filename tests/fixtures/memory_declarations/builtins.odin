package declarations

import bi "base:builtin"

plain_drop :: proc() {
    p := new(int)
    _ = p^
}

qualified_drop :: proc() {
    p := bi.new(int)
    _ = p^
}

plain_free :: proc() {
    p := new(int)
    free(p)
}

qualified_free :: proc() {
    p := new(int)
    bi.free(p)
}

plain_array :: proc() {
    q: [dynamic]int
    reserve(&q, 12)
    delete(q)
}

qualified_array :: proc() {
    q: [dynamic]int
    bi.reserve(&q, 12)
    bi.delete(q)
}

qualified_reset :: proc() {
    bi.free_all(context.temp_allocator)
}

local_group :: proc() {
    p := new(int)
    free(p)
    p^ = 42
    free :: proc{read}
    read :: proc(p: ^int) { _ = p^ }
}
