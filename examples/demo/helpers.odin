package main

import "core:fmt"

Vector :: struct { x, y: f32 }
Mode :: enum { Idle, Active }

print_value :: proc(value: i32) { fmt.println(value) }

// The deferred print runs when either return exits the procedure.
example_source :: proc(value: i32) -> i32 {
    defer fmt.println("finished")
    if value > 0 { return value * 2 }
    return 0
}
