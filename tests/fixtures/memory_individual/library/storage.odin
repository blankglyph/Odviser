package storage

import "core:mem"
import "core:fmt"

Item :: struct { n: int, allocator: mem.Allocator }

configure :: proc(target: ^Item, a := context.allocator) -> ^Item {
    target.allocator = a
    scratch := new(int, a)
    free(scratch, a)
    result := target
    return result
}

duplicate :: proc(input: ^Item, a := context.allocator) -> ^Item {
    result := new_clone(input^, a)
    return result
}

forward_duplicate :: proc(input:^Item, unused, storage:mem.Allocator) -> ^Item {
    return duplicate(input, storage)
}

reuse :: proc(buffer: []byte, a := context.allocator) -> []byte {
    return buffer[:]
}

empty_table :: proc(a := context.allocator) -> map[int]int {
    return make(map[int]int, a)
}

reserve_items :: proc(n:int) -> [dynamic]int {
    return make([dynamic]int, 0, n)
}

raw_storage :: proc(a := context.allocator) -> rawptr {
    p, _ := mem.alloc(16, allocator=a)
    return p
}

temporary_label :: proc(n:int) -> string {
    return fmt.tprintf("item %d",n)
}
