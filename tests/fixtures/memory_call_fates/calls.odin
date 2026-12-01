package calls

import "core:mem"
import "core:strings"

remember :: proc() -> string { return strings.clone("result") }
two_callers :: proc() {
    freed := remember()
    delete(freed)
    leaked := remember()
    _ = len(leaked)
}

using_allocator :: proc(allocator := context.allocator) -> ^int {
    return new(int, allocator)
}
two_allocators :: proc() {
    scratch := using_allocator(context.temp_allocator)
    heap := using_allocator(context.allocator)
    _ = scratch^ + heap^
}

wrapped :: proc() -> string { return remember() }
nested :: proc() {
    owned := wrapped()
    defer delete(owned)
    dropped := wrapped()
    _ = len(dropped)
}

Holder :: struct { data: ^int }
save_results :: proc(h: ^Holder, buddy: ^mem.Buddy_Allocator) {
    h.data = using_allocator(context.temp_allocator)
    h.data = using_allocator(context.allocator)
    allocator := mem.buddy_allocator(buddy)
    owned := using_allocator(allocator)
    h.data = owned
    free(owned, allocator)
}

release_locally :: proc(allocator := context.allocator) {
    p := new(int, allocator)
    free(p, allocator)
}
two_free_modes :: proc() {
    release_locally(context.temp_allocator)
    release_locally(context.allocator)
}

pair :: proc() -> (int, string) { return 42, strings.clone("second result") }
use_pair :: proc() {
    first, owned := pair()
    delete(owned)
    second, dropped := pair()
    _ = first + second + len(dropped)
}

ambiguous :: proc(flag: bool) {
    allocator := context.allocator if flag else context.temp_allocator
    p := using_allocator(allocator)
    _ = p^
}

make_holder :: proc() -> (Holder,bool) { return {data=new(int)},true }
record_callers :: proc() {
    owned, _ := make_holder()
    free(owned.data)
    dropped, _ := make_holder()
    _ = dropped.data^
}
