package context_break_map

Item :: struct { value: int }

read_context :: proc() {
    current := context
    allocator := context.allocator
    index := current.user_index
    context.user_ptr = nil
}

map_types :: proc() {
    Type :: map[[2]int]map[string]^Item
    value_type: typeid = map[string][]Item
    items := make(map[string]Item)
    item := items["first"]
}

shadowed_make :: proc(make: proc(T: typeid) -> bool) -> bool {
    return make(map[string]int)
}

mark :: proc(x: int) {}

exits :: proc(items: []int, stop: bool) {
    outer: for i := 0; i < len(items); i += 1 {
        section: {
            for item in items {
                choice: if item == 0 {
                    if stop { break outer }
                    break choice
                }
                if item < 0 { break section }
                break
            }
            mark(1)
        }
        mark(2)
    }
    mark(3)
}
