package calls

import ops "effects"
import q "core:container/queue"

visit_alias :: ops.visit
Marker :: i64

direct :: proc() {
    p := ops.alloc_wide(i64(0))
    free(p)
}

grouped :: proc() {
    p := ops.allocate(i64(0))
    free(p)
}

released :: proc() {
    p := new(int)
    visit_alias(tag = i64(1), p = p)
}

observed :: proc() {
    p := new(int)
    marker := 1
    ops.visit(p, marker)
    _ = p^
}

local_group :: proc() {
    p := new(int)
    local_visit(p, i64(1))
    local_visit :: proc{ops.observe, ops.discard}
}

local_alias :: proc() {
    visit :: ops.visit
    p := new(int)
    visit(p, int(1))
    _ = p^
}

local_type :: proc() {
    Marker :: int
    kind: Marker
    p := new(int)
    visit_alias(p, kind)
    _ = p^
}

nested_locals :: proc(data: rawptr, rows, columns: int, stop: bool) {
    cells := cast([^]u16)data
    total: f32
    for y in 0..<rows {
        if stop { return }
        for x in 0..<columns {
            lane := (y&1)*2+(x&1)
            v := f32(cells[y*columns+x])
            if lane == 3 { v = 0 }
            total += v
        }
    }
    local_visit :: proc{ops.observe, ops.discard}
    marker := i64(total)
    p := new(int)
    local_visit(p, marker)
}

generic_visit :: proc(tag: $T) {
    p := new(int)
    ops.visit(p, tag)
    _ = p^
}

instantiate :: proc() {
    generic_visit(i64(1))
    generic_visit(int(1))
}

queue_many :: proc(queue: ^q.Queue(i64)) {
    _, _ = q.push(queue, i64(1), i64(2), i64(3))
}

queue_one :: proc(queue: ^q.Queue(i64)) {
    _, _ = q.push(q = queue, elem = i64(1))
}

queue_slice :: proc(queue: ^q.Queue(i64), items: []i64) {
    _, _ = q.push(queue, ..items)
}
