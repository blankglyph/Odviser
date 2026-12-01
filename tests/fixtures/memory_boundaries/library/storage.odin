package storage

create :: proc() -> ^int { return new(int) }
destroy :: proc(p: ^int) { free(p) }
finish :: proc(p: ^int) { destroy(p) }
initialize :: proc(p: ^int) -> ^int { p^ = 7; return p }
tail :: proc(data: []byte) -> []byte { return data[1:] }

foreign import c "system:c"
foreign c { inspect_or_keep :: proc(p: ^int) --- }

allocate_after_call :: proc(input: ^int) -> ^int {
    inspect_or_keep(input)
    return new(int)
}
