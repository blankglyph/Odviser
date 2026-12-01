package order

import "core:mem"

Item :: struct { p: ^int }

fresh :: proc() -> ^int { return new(int) }
get :: proc(x: ^Item) -> ^int { return x.p }
dispose :: proc(x: ^Item) { free(x.p) }
read_item :: proc(x: ^Item) -> int { return x.p^ }
release_when :: proc(x: ^Item, flag: bool) { if flag { dispose(x) } }
outer_dispose :: proc(x: ^Item) { alias := x; dispose(alias) }
read_pointer :: proc(p: ^int) -> int { return p^ }
outer_read :: proc(x: ^Item) -> int { p := get(x); return read_pointer(p) }
replace :: proc(x: ^Item, p: ^int) { x.p = p }

sibling_calls :: proc() -> int {
    x := Item{p=new(int)}
    dispose(&x)
    return read_item(&x)
}

nested_alias_result :: proc() -> int {
    x := Item{p=fresh()}
    alias := &x
    outer_dispose(alias)
    return outer_read(&x)
}

double_sibling :: proc() {
    x := Item{p=new(int)}
    outer_dispose(&x)
    dispose(&x)
}

reversed :: proc() -> int {
    x := Item{p=new(int)}
    v := read_item(&x)
    dispose(&x)
    return v
}

different_receivers :: proc() -> int {
    a := Item{p=fresh()}
    b := Item{p=fresh()}
    dispose(&a)
    v := read_item(&b)
    dispose(&b)
    return v
}

replaced :: proc() -> int {
    x := Item{p=fresh()}
    dispose(&x)
    x.p = fresh()
    v := read_item(&x)
    dispose(&x)
    return v
}

replaced_in_helper :: proc() -> int {
    x := Item{p=fresh()}
    dispose(&x)
    replace(&x, fresh())
    v := read_item(&x)
    dispose(&x)
    return v
}

conditional :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    release_when(&x, flag)
    return read_item(&x)
}

disabled :: proc() -> int {
    x := Item{p=new(int)}
    release_when(&x, false)
    v := read_item(&x)
    dispose(&x)
    return v
}

enabled :: proc() -> int {
    x := Item{p=new(int)}
    release_when(&x, true)
    return read_item(&x)
}

exclusive :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    release_when(&x, flag)
    if !flag { v := read_item(&x); dispose(&x); return v }
    return 0
}

use_fresh :: proc() -> int {
    p := fresh()
    v := read_pointer(p)
    free(p)
    return v
}
different_instance :: proc() -> int {
    p := fresh()
    free(p)
    return use_fresh()
}

replace_pointer :: proc(slot: ^^int, p: ^int) { slot^ = p }

saved_alias :: proc() -> int {
    x := Item{p=new(int)}
    saved := get(&x)
    dispose(&x)
    replace_pointer(&x.p, fresh())
    return read_pointer(saved)
}

conditional_replacement :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    dispose(&x)
    if flag { x.p = fresh() }
    return read_item(&x)
}

only_replacement_read :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    dispose(&x)
    if flag { x.p = fresh() }
    if flag { v := read_item(&x); dispose(&x); return v }
    return 0
}

field_through_out :: proc() -> int {
    x := Item{p=fresh()}
    dispose(&x)
    replace_pointer(&x.p, fresh())
    v := read_item(&x)
    dispose(&x)
    return v
}

old_before_new :: proc() -> int {
    x := Item{p=fresh()}
    dispose(&x)
    return use_fresh()
}

// The only return carrying p skips every release in the failing iteration.
try_make :: proc(flags: []bool) -> ^int {
    x := Item{p=new(int)}
    for flag in flags {
        if flag { dispose(&x); return nil }
    }
    return x.p
}
use_success :: proc(flags: []bool) -> int {
    p := try_make(flags)
    if p == nil { return 0 }
    v := read_pointer(p)
    free(p)
    return v
}

receiver_choice :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    y := Item{p=new(int)}
    selected := flag ? &x : &y
    dispose(selected)
    return read_item(&x)
}

other_choice :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    y := Item{p=new(int)}
    selected := flag ? &x : &y
    dispose(selected)
    if flag { return read_item(&y) }
    return read_item(&x)
}

make_item :: proc() -> ^Item {
    x := new(Item)
    x.p = new(int)
    return x
}
factory_receivers :: proc() -> int {
    x := make_item()
    y := make_item()
    dispose(x)
    v := read_item(y)
    dispose(y)
    free(x)
    free(y)
    return v
}
factory_receiver_again :: proc() -> int {
    x := make_item()
    y := make_item()
    dispose(x)
    v := read_item(x)
    dispose(y)
    free(x)
    free(y)
    return v
}

make_value :: proc() -> Item { return {p=new(int)} }
distinct_returned_values :: proc() {
    factory := make_value
    for _ in 0..<2 {
        x := factory()
        defer dispose(&x)
        _ = read_item(&x)
    }
}

fresh_in :: proc(a: mem.Allocator) -> ^int { return new(int, a) }
free_in :: proc(p: ^int, a: mem.Allocator) { free(p, a) }
allocator_calls :: proc(arena: ^mem.Dynamic_Arena) -> int {
    heap := context.allocator
    pool := mem.dynamic_arena_allocator(arena)
    x := fresh_in(heap)
    y := fresh_in(pool)
    free_in(x, heap)
    free_in(y, pool)
    return read_pointer(x) + read_pointer(y)
}

read_other :: proc(unused, live: ^int) -> int { return live^ }
pass_old_use_new :: proc() -> int {
    old := fresh()
    other := fresh()
    free(old)
    v := read_other(old, other)
    free(other)
    return v
}

inside :: proc(flag: bool) -> int {
    x := Item{p=new(int)}
    release_when(&x, flag)
    return read_item(&x)
}
inside_forward :: proc(flag: bool) -> int { return inside(flag) }
call_inside :: proc() -> int { return inside_forward(false) + inside_forward(true) }

deferred_item :: proc() -> ^Item {
    x := new(Item)
    defer x.p = new(int)
    return x
}
deferred_factory :: proc() -> int {
    x := deferred_item()
    dispose(x)
    return read_item(x)
}
indirect_copies :: proc() -> int {
    reader := read_other
    a := fresh()
    b := fresh()
    free(a)
    v := reader(a,b)
    free(b)
    return v
}

Nested :: struct { item: Item }
dispose_nested :: proc(x: ^Nested) { dispose(&x.item) }
nested_receivers :: proc() -> int {
    a := Nested{item=Item{p=new(int)}}
    b := Nested{item=Item{p=new(int)}}
    dispose_nested(&a)
    v := read_item(&b.item)
    dispose_nested(&b)
    return v
}
nested_same :: proc() -> int {
    a := Nested{item=Item{p=new(int)}}
    dispose_nested(&a)
    return read_item(&a.item)
}
