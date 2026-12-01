package paths

import "base:runtime"
import "core:c"
import "core:mem"
import sdl "vendor:sdl3"

foreign import external "system:kernel32.lib"
foreign external { consume :: proc "c" (cookie: rawptr, data: rawptr) --- }

hand_off :: proc(cookie: rawptr) {
    p := new(int)
    alias := p
    consume(cookie, alias)
}

container :: proc() {
    p := new(int)
    items := make([dynamic]^int, 0)
    append(&items, p)
    owned := items[0]
    free(owned)
    delete(items)
}

deliver :: proc "c" (userdata: rawptr, files: [^]cstring, filter: c.int) {
    context = runtime.default_context()
    free(userdata)
}

register :: proc() {
    p := new(int)
    sdl.ShowSaveFileDialog(deliver, p, nil, nil, 0, nil)
}

scratch :: proc() {
    p := new(int, context.temp_allocator)
    _ = p^
    free_all(context.temp_allocator)
}

// Static input only.
stale :: proc() {
    p := new(int)
    alias := p
    free(p)
    alias^ = 1
}

release_when :: proc(p: ^int, flag: bool) {
    if flag { free(p) }
}
conditional :: proc(flag: bool) {
    p := new(int)
    release_when(p, flag)
    p^ = 2
}

use_when :: proc(p: ^int, flag: bool) {
    free(p)
    if flag { p^ = 3 }
}

different_arguments :: proc() {
    safe := new(int)
    use_when(safe, false)
    bad := new(int)
    use_when(bad, true)
}

unused_result :: proc() {
    unused := new(int)
}

reset_before :: proc() {
    free_all(context.temp_allocator)
    p := new(int, context.temp_allocator)
    _ = p^
}

reset_if :: proc(a: mem.Allocator, enabled: bool) {
    if enabled { free_all(a) }
}

reset_through :: proc() {
    p := new(int, context.temp_allocator)
    reset_if(context.temp_allocator, false)
    _ = p^
    reset_if(context.temp_allocator, true)
}

dispose :: proc(p: ^int) { free(p) }
double_wrapper :: proc() {
    p := new(int)
    dispose(p)
    dispose(p)
}

make_pointer :: proc(a: mem.Allocator) -> ^int { return new(int, a) }
mixed_warning :: proc() {
    scratch := make_pointer(context.temp_allocator)
    _ = scratch^
    owned := make_pointer(context.allocator)
    free(owned)
    owned^ = 4
}

Path_Owner :: struct { child: ^int }

store_and_release :: proc(owner: ^Path_Owner) {
    owner.child = make_pointer(context.allocator)
    dispose(owner.child)
}

own_locally :: proc() {
    owner: Path_Owner
    store_and_release(&owner)
}
