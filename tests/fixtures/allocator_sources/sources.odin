package sources

import "core:fmt"
import "core:mem"
import "core:strings"

formatted :: proc() {
    value := "field"
    scratch := fmt.aprintf("%s %s", value, value, allocator=context.temp_allocator)
    ordinary := fmt.aprintf("%s %s", value, value)
    printed_allocator := fmt.aprintf("%s %v", value, context.temp_allocator)
    explicit := fmt.aprintf("%s %v", value, context.temp_allocator, allocator=context.allocator)
    _ = len(scratch) + len(ordinary) + len(explicit) + len(printed_allocator)
}

format_many :: proc(values: ..any, allocator := context.allocator) -> string {
    return strings.clone("project variadic", allocator) or_else ""
}
call_many :: proc() {
    a := format_many(1, context.temp_allocator, 3)
    b := format_many(1, 2, 3, allocator=context.temp_allocator)
    _ = len(a) + len(b)
}

Provider :: struct { fetch: proc(allocator: mem.Allocator) -> ^int }
fetch :: proc(allocator: mem.Allocator) -> ^int { return new(int, allocator) }
invoke :: proc(tag: int, provider: Provider, pool: mem.Allocator) -> ^int {
    return provider.fetch(pool)
}
provide :: proc() {
    p := invoke(provider={fetch=fetch}, pool=context.temp_allocator, tag=1)
    _ = p^
}

record_error :: proc(pool: mem.Allocator) -> string { return fmt.aprintf("%d %d", 1, 2, allocator=pool) }
transaction :: proc(fail: bool) {
    committed := false
    defer if !committed { _ = record_error(context.temp_allocator) }
    if fail { return }
    _ = record_error(context.allocator)
    committed = true
}

release :: proc(p: ^int) { free(p) }
choose_exit :: proc(fail: bool) {
    first := new(int)
    second := new(int)
    value := first
    committed := false
    defer if !committed { release(value) }
    {
        defer _ = len("inner cleanup")
        if fail { return }
        value = second
        committed = true
        return
    }
}

later_registration :: proc(fail: bool) {
    if fail { return }
    defer _ = record_error(context.allocator)
}

adjust_outer :: proc(fail: bool) {
    cancel := false
    defer if cancel { _ = record_error(context.temp_allocator) }
    {
        defer if fail { cancel = true }
        if fail { return }
    }
}

maybe :: proc(ok: bool) -> (int, bool) { return 1, ok }
short_return :: proc(ok: bool) -> bool {
    done := false
    defer if !done { _ = record_error(context.temp_allocator) }
    _ = maybe(ok) or_return
    done = true
    return true
}

leave_loop :: proc(stop: bool, numbers: []int) {
    done := false
    defer if !done { _ = record_error(context.allocator) }
    outer: for n in numbers {
        breaking, continuing := false, false
        defer if breaking { _ = record_error(context.allocator) }
        defer if continuing { _ = record_error(context.temp_allocator) }
        switch n {
        case 1: if stop { breaking = true; break outer }
        case 2: continuing = true; continue outer
        }
        done = true
    }
    done = true
}

leaf :: proc(pool: mem.Allocator) -> ^int { return new(int, pool) }
unindexed :: proc(source := context.allocator) -> ^int { return leaf(source) }
required :: proc(source: mem.Allocator) -> ^int { return new(int, source) }

opaque :: proc(get: proc() -> mem.Allocator) -> ^int { return from_opaque(get()) }
from_opaque :: proc(source := context.allocator) -> ^int { return new(int, source) }
