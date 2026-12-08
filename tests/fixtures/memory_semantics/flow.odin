package semantics

import "core:strings"

direct :: proc() { p := new(int); free(p) }
alias :: proc() { p := new(int); q := p; free(q) }
lost :: proc() { p := new(int); p = nil; free(p) }

maybe :: proc(x: bool) {
    p := new(int)
    if x { free(p) }
}

complement :: proc(x: bool) {
    p := new(int)
    if x { free(p) }
    if !x { free(p) }
}

rebound :: proc() {
    p := new(int)
    defer free(p)
    p = new(int)
}

late_read :: proc() {
    p := new(int)
    defer _ = p^
    defer free(p)
}

early_read :: proc() {
    p := new(int)
    defer free(p)
    defer _ = p^
}

twice :: proc() {
    p := new(int)
    for i in 0..<2 { defer free(p) }
}

once_each :: proc() {
    for i in 0..<2 {
        p := new(int)
        defer free(p)
    }
}

Box :: struct { ptr: ^int }
separate :: proc() {
    a, b := Box{new(int)}, Box{new(int)}
    free(a.ptr)
    free(b.ptr)
}
same_field :: proc() {
    a, b := Box{new(int)}, Box{new(int)}
    free(a.ptr)
    free(a.ptr)
    _ = b
}

Message :: struct { data: string, owned: bool }
finish :: proc(m: ^Message) {
    if m.owned { delete(m.data) }
}
transfer :: proc() {
    m := Message{strings.clone("payload"), true}
    finish(&m)
}
loan :: proc() {
    p := strings.clone("loan")
    m := Message{p, false}
    finish(&m)
    delete(p)
}

factory :: proc() -> ^int { return new(int) }
keep :: proc() { free(factory()) }
discard :: proc() { _ = factory() }

release :: proc(p: ^int) { free(p) }
forward :: proc(p: ^int) { release(p) }
nested :: proc() {
    p := new(int)
    forward(p)
    _ = p^
}

callback :: proc() {
    f := release
    p := new(int)
    f(p)
}

supplied :: proc(f: proc(p: ^int)) {
    p := new(int)
    f(p)
}

pending: ^int
store :: proc() { pending = new(int) }

maybe_read :: proc(x: bool) {
    p := new(int)
    if x { free(p) }
    _ = p^
}

recurse :: proc(p: ^int, n: int) {
    if n == 0 { free(p); return }
    recurse(p, n-1)
}
countdown :: proc() { recurse(new(int), 2) }

generic :: proc($T: typeid) -> ^T { return new(T) }
generic_keep :: proc() { free(generic(int)) }
generic_drop :: proc() { _ = generic(f32) }

consume :: proc(p: ^int) { free(p) }
observe :: proc(p: ^f32) { _ = p }
dispatch :: proc{consume, observe}
overloads :: proc() {
    dispatch(new(int))
    dispatch(new(f32))
}
