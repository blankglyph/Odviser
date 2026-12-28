package state_when_package

false :: true

when false {
    // odviser:readonly p
    selected :: proc(p: ^int) { p^ = 42 }
} else {
    // odviser:readonly p
    selected :: proc(p: ^int) { _ = p^ }
}

// odviser:readonly p
read_only :: proc(p: ^int) {
    when !false { p^ = 99 }
    _ = p^
}
