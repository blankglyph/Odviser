package grain

acquire :: proc(flag: bool) -> ^int {
    p := new(int)
    if flag { p^ = 5 }
    return p
}

choose :: proc(p: ^int, fresh: bool) -> ^int {
    result := p
    if fresh { result = new(int) }
    return result
}

window :: proc(data: []byte, fresh: bool) -> []byte {
    if fresh { return make([]byte, 2) }
    return data[1:]
}

alias :: proc(p: ^int, flag: bool) -> ^int {
    if flag {
        p := 12
        _ = p
    }
    for i in 0..<2 { p^ = i }
    return p
}

dispose :: proc(flag: bool, p: ^int) {
    switch {
    case flag: p^ = 1
    case: p^ = 2
    }
    free(p)
}

maybe_dispose :: proc(p: ^int, flag: bool) {
    release_when(p, flag)
}

release_when :: proc(p: ^int, flag: bool) {
    if !flag { return }
    free(p)
}

foreign import c "system:c"
foreign c { opaque_source :: proc() -> ^int --- }

opaque :: proc() -> ^int { return opaque_source() }
