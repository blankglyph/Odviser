package memory_indirect

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:thread"
import dialogs "vendor:sdl3"

clear_alloc :: proc(a: mem.Allocator) { free_all(a) }
heap_only :: proc(a: mem.Allocator) { free_all(a) }
Reset :: proc(pool:mem.Allocator)

reset_via_pointer :: proc() {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator := mem.dynamic_arena_allocator(&arena)
    p := new(int, allocator)
    clear: Reset = clear_alloc
    clear(pool=allocator)
    _ = p^
    later := new(int, allocator)
    _ = later
    heap := heap_only
    heap(runtime.heap_allocator())
}

first :: proc() { left := fmt.tprintf("first"); _ = left }
second :: proc() { right := fmt.tprintf("second"); _ = right }
outside :: proc() { other := fmt.tprintf("outside"); _ = other }
invoke :: proc(f: proc()) { f() }

call_through_guard :: proc(flag: bool) {
    {
        runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
        f := first if flag else second
        invoke(f)
    }
    invoke(outside)
}

foreign import external "system:kernel32.lib"
foreign external {
    register_user :: proc(cb: proc "c" (cookie: rawptr), cookie, unrelated: rawptr) ---
    opaque_arg :: proc(p: rawptr) -> int ---
    observe_foreign :: proc "c" (p:rawptr) ---
}
Item :: struct { text: string }
unmodeled_callback :: proc "c" (cookie: rawptr) {
    context = runtime.default_context()
    item := (^Item)(cookie)
    delete(item.text)
    free(item)
}
unknown_registration :: proc() {
    cookie := new(Item)
    cookie.text = strings.clone("unmodeled cookie")
    unrelated := new(Item)
    unrelated.text = strings.clone("unmodeled unrelated")
    register_user(unmodeled_callback, cookie, unrelated)
}

dialog_done :: proc "c" (payload: rawptr, files: [^]cstring, filter: c.int) {
    context = runtime.default_context()
    free(payload)
    callback_temp := fmt.tprintf("async dialog")
    _ = callback_temp
}
worker :: proc(data: rawptr) {
    worker_temp := fmt.tprintf("worker")
    _ = worker_temp
    free(data)
}
known_registration :: proc() {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    cookie := new(int)
    unrelated := new(dialogs.DialogFileFilter)
    cb := dialog_done
    dialogs.ShowSaveFileDialog(userdata=cookie, filters=unrelated, callback=cb, window=nil, nfilters=1, default_location=nil)
    job := new(int)
    handle := thread.create_and_start_with_data(fn=worker,data=job)
    thread.join(handle)
    thread.destroy(handle)
}

ignore_int :: proc(x: int) {}
nested_unknown :: proc() {
    p := new(int)
    f := ignore_int
    f(opaque_arg(p))
}

observe_known :: proc "c" (p:rawptr) {}
mixed_target :: proc(flag:bool) {
    p:=new(int)
    f:=observe_known if flag else observe_foreign
    f(p)
}
