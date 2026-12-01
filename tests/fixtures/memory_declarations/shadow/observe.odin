package shadow

import bi "base:builtin"
import "core:mem"

observe :: proc(p: ^int) { _ = p^ }
free :: proc{observe}

after_observe :: proc() {
    p := new(int)
    free(p)
    p^ = 42
}

dispose :: proc(p: ^int) { bi.free(p) }
dispose_group :: proc{dispose_alias}
dispose_alias :: dispose

through_group :: proc() {
    p := new(int)
    dispose_group(p)
}

Callbacks :: struct { free: proc(p: ^int) }

shadowed_import :: proc() {
    bi := Callbacks{free = observe}
    p := new(int)
    bi.free(p)
    p^ = 42
}

inspect_capacity :: proc(q: ^[dynamic]int, wanted: int) { _ = cap(q^) >= wanted }
reserve :: proc{inspect_capacity}
inspect_allocator :: proc(a: mem.Allocator) { _ = a.data }
free_all :: proc{inspect_allocator}

shadowed_operations :: proc() {
    new :: proc($T: typeid) -> int { return size_of(T) }
    _ = new(int)
    q: [dynamic]int
    reserve(&q, 12)
    free_all(context.temp_allocator)
}
