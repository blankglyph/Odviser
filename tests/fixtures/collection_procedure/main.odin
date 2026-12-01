package collection_procedure

Mode :: enum { First, Second }
Point :: struct { x, y: f32 }
Bytes :: distinct []u8

collection_types :: proc(n: int, data: Bytes) {
    Width :: 2
    Grid :: [Width + 1][][dynamic; 8]u16
    Per_Mode :: [Mode][dynamic]map[string]int
    Points :: #soa[dynamic]Point
    Vector :: #simd[4]f32
    slice := make([]i64, n)
    dynamic_items, err := make([dynamic]Point, n)
    bytes := ([]u8)(data)
    defer delete(slice)
    defer delete(dynamic_items)
}

observe :: proc(value: int) {}
apply :: proc(callback: proc(x: int) -> int, value: int) -> int { return callback(value) }

literal_calls :: proc(value: int) -> bool {
    Factor :: 3
    early := twice(value)
    twice :: proc(x: int) -> int {
        if x < 0 { return twice(-x) }
        return x * Factor
    }
    passed := apply(proc(x: int) -> int { return x + 1 }, early)
    number, ok := (proc(x: int) -> (number: int, ok: bool) {
        defer observe(x)
        nested :: proc(x: int) -> int { return twice(x) }
        number = nested(x)
        ok = true
        return
    })(passed)
    callback := proc(x: int) -> int { return x }
    callback = twice
    final := callback(number)
    return ok && final > 0
}
