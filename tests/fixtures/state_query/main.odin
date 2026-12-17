package state_query

State :: struct { mode: int }
Unused :: struct { first, never: int }
state, other: State
initial := State{mode = 8}

observe :: proc(p: ^int) { _ = p }

edit :: proc(s: ^State) {
    s.mode += 1
    s^ = {}
    local := s^
    local.mode = 2
    observe(&s.mode)
}

touch :: proc(s: ^State) { observe(&s.mode) }
inspect :: proc(s: ^State) -> int { return s.mode + s.mode }

reset :: proc(ok: bool) {
    if ok { state.mode, other.mode = 3, 4 }
    defer other = {}
    state = State{mode = 5}
}

read_only :: proc(x: Unused) -> int { return x.first }
