package state_aliases

Node :: struct {
    value: int,
    next: ^Node,
    data: []int,
    fixed: [2]int,
}
Wrapper :: struct { using node: Node }
saved: ^Node

chain :: proc(p: ^Node) { q := p; r := q; n := &r.value; m := n; m^ += 1 }
swap :: proc(a, b: ^Node) { x, y := a, b; x, y = y, x; x.value = 3 }
clear_local :: proc(p: ^Node) {
    q := p
    tmp: Node
    q = &tmp
    q.value = 3
}
choose :: proc(a, b: ^Node, pick: bool) {
    q := a
    if pick { q = b }
    q.value = 4
}
replace :: proc(a, b, c: ^Node, pick: bool) {
    q := a
    if pick { q = b } else { q = c }
    q.value = 5
}
ternary :: proc(a, b: ^Node, pick: bool) {
    q := a if pick else b
    q.value += 1
}
cases :: proc(a, b, c: ^Node, which: int) {
    q := a
    switch which {
    case 0: q = b
    case:   q = c
    }
    q.value = 6
}
loop :: proc(a, b, c: ^Node, count: int) {
    x, y := a, b
    for i := 0; i < count; i += 1 {
        x.value += 1
        x, y = y, c
    }
}
back :: proc(a, b: ^Node, count: int) {
    q := a
    for i := 0; i < count; i += 1 {
        q = b
        if i == 1 { break }
        q = a
    }
    q.value = 7
}
late :: proc(p: ^Node) { q := p; defer q.value += 1 }
nested :: proc(p: ^Node) { q := p; { q: Node; q.value = 2 }; _ = q.value }
copy_inline :: proc(p: ^Node) {
    q := p^
    r := &q
    r.value += 1
    a := q.fixed[:]
    a[0] = 9
}
copy_ptr :: proc(p: ^Node) { q := p^; r := q.next; r.value = 8 }
copy_slice :: proc(p: ^Node) { q := p^; a := q.data; s := a[1:]; s[0] += 1 }
slice_alias :: proc(xs: []int) { tail := xs[1:]; n := &tail[0]; n^ = 9 }
store_ptr :: proc(p: ^Node) { a := p; saved = a }
return_ptr :: proc(p: ^Node) -> ^Node { a := p; return a }
container :: proc(p: ^Node) { q := p; items := [1]^Node{q}; _ = items }
invoke :: proc(p: ^Node, f: proc(^Node)) { q := p; f(q) }
mixed :: proc(a, b: ^Node, pick: bool) {
    a.value = 1
    q := a
    if pick { q = b }
    saved = q
}
depth :: proc(p: ^Node) { x := p.next; y := x.next; y.value = 9 }
cycle :: proc(p: ^Node) {
    q := p
    for q != nil { q = q.next }
}
early :: proc(a, b: ^Node, pick: bool) {
    q := a
    if pick { q = b; return }
    q.value = 10
}
post :: proc(a, b: ^Node, count: int) {
    q, r := a, a
    i := 0
    for ; i < count; q = r {
        q.value += 1
        i += 1
        if i == 1 { r = b; continue }
        r = a
    }
}
address_join :: proc(a, b: ^Node, pick: bool) {
    q := a
    if pick { q = b } else { _ = &q }
    h := &q
    h^^.value = 12
}
pin :: proc(a, b: ^Node) {
    q := a
    n := &q.value
    q = b
    n^ = 13
}
field_slot :: proc(p: ^Node) {
    tmp: Node
    slot := &tmp.next
    tmp = p^
    slot^^.value = 14
}

// A short-circuit exit can bypass the last assignment in a loop.
short_break :: proc(p: ^Node, ok: bool) {
    local: Node
    q := &local
    for _ in 0..<1 {
        q = p
        ok or_break
        q = &local
    }
    q.value += 1
}
short_continue :: proc(p: ^Node, ok: bool) {
    local: Node
    q := &local
    for _ in 0..<1 {
        q = p
        ok or_continue
        q = &local
    }
    q.value += 1
}
short_fallthrough :: proc(p: ^Node, ok: bool) {
    local: Node
    q := &local
    for _ in 0..<1 {
        q = p
        ok or_break
        q.value += 1
        q = &local
    }
}
short_replaced :: proc(p: ^Node, ok: bool) {
    local: Node
    q := p
    for _ in 0..<1 {
        q = &local
        ok or_break
    }
    q = &local
    q.value += 1
}

// The deferred statement evaluates the receiver at scope exit.
late_using :: proc(p: ^Node) {
    local: Node
    using q := &local
    defer value = 52
    q = p
}
late_caller :: proc(p: ^Node) { late_using(p) }
late_choice :: proc(p: ^Node, pick: bool) {
    local: Node
    using q := &local
    defer value += 1
    if pick { q = p }
}
late_copy :: proc(p: ^Node) {
    using q: Node
    defer {
        value = 1
        next.value = 2
        data[0] = 3
    }
    q = p^
}
late_inline :: proc(p: ^Node) {
    using q: Node
    defer value = 4
    q = p^
}
late_promoted :: proc(p: ^Wrapper) {
    local: Wrapper
    using q := &local
    // The analyzer selects the outer arm but cannot fold the inner test.
    when true {
        when size_of(int) > 0 { defer value = 5 }
    }
    q = p
}
late_call :: proc(p: ^Node) {
    local: Node
    using q := &local
    defer chain(next)
    q = p
}
late_restore :: proc(p: ^Node) {
    local: Node
    using q := &local
    defer { value += 1; value -= 1 }
    q = p
}
late_scoped :: proc(p: ^Node) {
    local: Node
    using q := &local
    { defer value = 6; defer q.value = 7 }
    q = p
}
late_outer :: proc(p: ^Node) {
    local: Node
    using q := &local
    defer value = 8
    { defer q.fixed[0] = 9 }
    { q = p }
}
late_separate :: proc(p: ^Node) {
    local: Node
    q := &local
    defer _ = q.value
    q = p
    q = &local
    defer q.value = 12
}
using_pin :: proc(p: ^Node) {
    local: Node
    using q := &local
    slot := &value
    q = p
    slot^ = 10
}
using_slot :: proc(p: ^Node) {
    using q: Node
    slot: ^^Node
    { slot = &next }
    q = p^
    slot^^.value = 11
}
