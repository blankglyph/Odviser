package state_access

import m "model"

Workspace :: struct { using content: m.Alias }
Editor :: struct {
    using workspace: Workspace,
    other: ^m.Content,
}
Content :: struct { mode: int }
total: int = 7
initial := m.Content{mode = total}

edit :: proc(a: ^Editor, b: ^Editor, enabled: bool) {
    if enabled { a.mode = 1 }
    b.workspace.content.mode += a.mode
    a.mode, b.mode = b.mode, a.mode
    _ = &a.mode
    _ = a.mode + a.mode
    defer b.mode = 0
    a.preferred = 2
    a.content = {}
    b.other = nil
    total += 1
    m.total = total
    {
        total := total
        total += 1
        _ = total
    }
}

copy_and_reset :: proc(a: ^Editor) {
    dup := a^
    dup.mode = 3
    a^ = {}
    a.other.mode = 4
    local := Content{mode = 5}
    local.mode = 6
    f := proc(e: ^Editor) { e.mode = 9 }
    _ = f
}

put :: proc(p: ^int, value: int) { p^ = value }
forward :: proc(e: ^Editor) { put(&e.mode, 10) }

loop :: proc(data: []m.Content) {
    for &item in data { item.mode = 5 }
    data[0].mode = 8
}

fresh :: proc() {
    tab := new(m.Content)
    tab.mode = 7
    free(tab)
}
