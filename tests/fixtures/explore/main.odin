package explore

import math "lib"

Vector :: struct { x, y: f32 }
Mode :: enum { Idle, Active }
global_value: i32
ANSWER :: 42

// A documented concrete procedure with an indirect call and a deferred assignment.
calculate :: proc(value: i32, callback: proc(i32) -> i32) -> i32 {
    defer global_value = 0
    result := math.double(value)
    return callback(result)
}
choose_i :: proc(value:i32) -> i32 { return value }
choose_f :: proc(value:f32) -> f32 { return value }
choose :: proc{choose_i,choose_f}
identity :: proc(value:$T) -> T { return value }
when ODIN_OS == .Windows { platform_value :: 1 } else { platform_value :: 2 }
