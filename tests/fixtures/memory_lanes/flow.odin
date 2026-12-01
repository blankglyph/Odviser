package lanes

// Static analyzer input. On arm 1 the final read reaches released storage.
after_control :: proc(items: []int, mode: int) {
    if mode < 0 { return }
    p := new(int)
    for item in items { _ = item }
    switch mode {
    case 1: free(p)
    case 2: _ = mode
    case:   _ = items
    }
    later := p^
    _ = later
}

dispose :: proc(p: ^int) { free(p) }

choose_storage :: proc(replace: bool) {
    first := new(int)
    second := new(int)
    selected := first
    if replace { selected = second }
    dispose(selected)
}

clear_buffer :: proc(buffer: ^[dynamic]int) {
    delete(buffer^)
    buffer^ = nil
}

descriptor_caller :: proc() {
    buffer := make([dynamic]int, 1)
    descriptor := &buffer
    clear_buffer(descriptor)
    _ = len(buffer)
}
