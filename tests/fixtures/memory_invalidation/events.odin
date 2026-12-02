package events

import "core:mem"
import "core:slice"
import "core:strings"

Holder :: struct { window:[]u8 }

// Static analysis inputs. These procedures are indexed, never executed.
release_source :: proc() {
    storage:=make([]u8,8)
    window:=storage[1:]
    unused:=storage[2:]
    holder:Holder
    holder.window=window
    independent:=slice.clone(window)
    rebound:=storage[3:]
    rebound=independent[:]
    delete(storage)
    _=window[0]
    _=window[1]
    _=holder.window[0]
    _=independent[0]
    _=rebound[0]
    delete(independent)
}

resize_source :: proc() {
    storage:=make([]u8,8)
    before:=storage[:]
    copy:=slice.clone(before)
    resized,err:=mem.resize_bytes(storage,32)
    if err==nil {
        _=before[0]
        _=resized[0]
    } else {
        _=before[1]
    }
    _=copy[0]
    delete(copy)
}

reset_source :: proc() {
    arena:mem.Arena
    buffer:[2048]u8
    mem.arena_init(&arena,buffer[:])
    alloc:=mem.arena_allocator(&arena)
    storage:=make([]u8,8,alloc)
    view:=storage[:]
    separate:=slice.clone(view)
    together:=slice.clone(view,allocator=alloc)
    free_all(alloc)
    _=view[0]
    _=separate[0]
    _=together[0]
    delete(separate)
}

scope_source :: proc() {
    escaped:^int
    {
        local:=24
        escaped=&local
    }
    _=escaped^
}

retire :: proc(alloc:mem.Allocator) { free_all(alloc) }

reset_in_callee :: proc() {
    arena:mem.Arena
    buffer:[2048]u8
    mem.arena_init(&arena,buffer[:])
    alloc:=mem.arena_allocator(&arena)
    word:=strings.clone("source",allocator=alloc)
    suffix:=word[1:]
    unused:=word[2:]
    saved:=strings.clone(suffix)
    retire(alloc)
    _=suffix[0]
    _=saved[0]
    delete(saved)
}

choose_backing :: proc(first:bool) {
    a:=make([]u8,4)
    b:=make([]u8,4)
    view:=a[:] if first else b[:]
    unused:=b[:]
    if first { unused=a[1:] }
    delete(a)
    if !first { _=view[1] }
    if first { _=view[0] }
    delete(b)
}
