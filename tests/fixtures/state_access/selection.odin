#+feature using-stmt
package state_access

Leaf :: struct { n: int }
Host :: struct { leaf: Leaf, second: [2]Leaf, link: ^Leaf }
Detached :: struct { link: ^Leaf, items: []Leaf }
Payload :: union { Leaf, ^Leaf }
n: int

replace :: proc(host: ^Host, next: Host, detached: ^Detached) {
    host^ = next
    detached^ = {}
    host.link = nil
}

promote :: proc(using x: ^Leaf) {
    n = 1
    {
        n := 2
        _ = n
    }
    n += 3
}

guarded :: proc(value: Payload, flag: bool) {
    if !flag { return }
    switch v in value {
    case Leaf: _ = v.n
    case ^Leaf: v.n = 7
    }
}

target :: proc(x: ^Leaf) {
    when ODIN_OS == .Windows { x.n = 8 } else { x.n = 9 }
}

collision :: proc(x: ^Leaf) {
    using local := x^
    n = 4
    _ = local
}

no_eval :: proc(x: ^Leaf) {
    _ = size_of(x.n)
    _ = type_of(x.n)
}

Platform :: struct { windows, other: int }
when ODIN_OS == .Windows {
    configure :: proc(p: ^Platform) { p.windows = 1 }
} else {
    configure :: proc(p: ^Platform) { p.other = 1 }
}

calibrate :: proc(p: ^Platform, enabled: bool) {
    if !enabled { return }
    p.windows += 2
}

Left :: struct { flag: int }
Right :: struct { flag: int }
seed: int = 1
pair :: proc(x: int) -> (Left, Right) { return Left{x}, Right{x} }
inspect :: proc() {
    first, second := pair(seed)
    first.flag = second.flag
}
