package copies

State :: enum { Idle, Ready }
Geometry :: struct { weights: [3][4]f32, state: State }
Packet :: struct {
    geometry: Geometry,
    sequence: u128,
    samples: []f32,
    handles: [2]^int,
    encoded: uintptr,
    payload: ^int,
}

snapshot :: proc(input: Packet) -> Packet {
    result := input
    return result
}

inspect :: proc(input: ^Packet) -> f32 {
    return input.geometry.weights[0][0]
}

balanced :: proc() {
    source := Packet{payload = new(int)}
    copied := snapshot(source)
    free(copied.payload)
}
