package defer_slice_continue

step :: proc() -> int { return 1 }
observe :: proc(x: int) {}
keep_going :: proc() -> bool { return true }

repeat_and_exit :: proc(items: []int) {
    for keep_going() {
        for item in items {
            if item == 0 { break }
            observe(item)
        }
    }
    for { break }
    for _ in items {}
}
values :: proc() -> []int { return nil }
low_bound :: proc() -> int { return 0 }
high_bound :: proc() -> int { return 1 }

control :: proc(items: []int) {
    defer observe(step())
    {
        defer observe(2)
    }
    defer observe(3)
    outer: for i := 0; i < len(items); i += step() {
        defer observe(i)
        for item in items {
            if item < 0 { continue outer }
            if item == 0 { continue }
            observe(item)
        }
    }
}

Bytes :: distinct []u8
Buffer :: distinct [8]u8
Limited :: [dynamic; 8]u8
Point :: struct { x, y: f32 }

slices :: proc(items: []int, text: string, ptr: [^]u8, named: Bytes, fixed: ^Buffer, dynamic_items: [dynamic]int, callback: proc() -> []u8) {
    whole := items[:]
    prefix := text[:1]
    suffix := ptr[1:]
    bounded := ptr[1:3]
    named_view := named[:]
    array_view := fixed[:]
    limited: Limited
    limited_view := limited[:]
    points: #soa[8]Point
    soa_view := points[:]
    dynamic_view := dynamic_items[:]
    computed := values()[low_bound():high_bound()]
    unknown := callback()[:]
}
