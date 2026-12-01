package memory_individual

import storage "../library"
import "base:runtime"
import "core:bufio"
import "core:io"
import "core:mem"
import "core:strings"

scanner_storage :: proc(reader: io.Reader) {
    local: bufio.Scanner
    _ = bufio.scanner_init(&local, reader)
    defer bufio.scanner_destroy(&local)
    owned := new(bufio.Scanner)
    alias := bufio.scanner_init(r=reader, s=owned)
    free(alias)
    lost := new(bufio.Scanner)
    _ = bufio.scanner_init(lost, reader)
    defer bufio.scanner_destroy(lost)
}

dependency_storage :: proc() {
    original := new(storage.Item)
    alias := storage.configure(a=context.allocator,target=original)
    copy := storage.duplicate(original)
    free(alias)
    buf := make([]byte, 4)
    view := storage.reuse(buf)
    delete(view)
    upper := strings.to_upper("text")
    delete(upper)
    _ = storage.empty_table()
    items := storage.reserve_items(4)
    delete(items)
    raw := storage.raw_storage()
    free(raw)
    label := storage.temporary_label(1)
    _ = label
    _ = copy
}

release_int :: proc(p:^int, a:mem.Allocator) { free(p,a) }

buddy_example :: proc(b:^mem.Buddy_Allocator) {
    a:=mem.buddy_allocator(b)
    freed:=new(int,a)
    held:=new(int,a)
    release_int(freed,a)
    freed^=1
    _=held^
}

buddy_double :: proc(b:^mem.Buddy_Allocator) {
    a:=mem.buddy_allocator(b)
    twice:=new(int,a)
    free(twice,a)
    free(twice,a)
}

arena_noop :: proc(d:^mem.Dynamic_Arena) {
    a:=mem.dynamic_arena_allocator(d)
    kept:=new(int,a)
    free(kept,a)
    kept^=1
    free(kept,a)
    other:=new(int,a)
    release_int(other,a)
    other^=2
    mem.dynamic_arena_reset(d)
}

Holder :: struct { data: ^int }
store_and_try :: proc(h:^Holder,d:^mem.Dynamic_Arena) {
    a:=mem.dynamic_arena_allocator(d)
    h.data=new(int,a)
    free(h.data,a)
    h.data^=1
}

buddy_container :: proc(b:^mem.Buddy_Allocator) {
    items:=make([dynamic]int,1,8,mem.buddy_allocator(b))
    delete(items)
    _=len(items)
    _=items[0]
}

arena_container :: proc(d:^mem.Dynamic_Arena) {
    items:=make([dynamic]int,0,8,mem.dynamic_arena_allocator(d))
    delete(items)
    _=len(items)
}

allocator_choice :: proc(d:^mem.Dynamic_Arena, flag:bool) {
    heap:=runtime.heap_allocator()
    pool:=mem.dynamic_arena_allocator(d)
    item:storage.Item
    copy:=storage.forward_duplicate(&item, pool, heap)
    picked:=heap if flag else pool
    mem.free(allocator=picked, ptr=copy)
    copy.n=2
}

stack_order :: proc(s:^mem.Stack, allocate_later:bool) {
    a:=mem.stack_allocator(s)
    first:=new(int,a)
    if allocate_later { _=new(int,a) }
    free(first,a)
    first^=3
}
