package verdicts

import "core:fmt"

// A guarded reset and a field that keeps temp memory across it. The overview
// should say which test the reset depends on, what the reset leaves behind,
// and what reads the retired memory afterwards.

State :: struct { title: string }

frame :: proc(s: ^State, count: int) {
    s.title = fmt.tprintf("frame %d", count)
    if count > 10 {
        free_all(context.temp_allocator)
        fmt.println(s.title)
    }
}

scratch :: proc() {
    words := fmt.tprintf("%d words", 3)
    fmt.println(words)
    free_all(context.temp_allocator)
}

main :: proc() {
    s: State
    frame(&s, 12)
    scratch()
}
