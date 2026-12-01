#+feature dynamic-literals
package lifecycles

import "base:runtime"
import "core:strings"

Child :: struct { text: string }
Packet :: struct {
    title: string,
    title_owned: bool,
    view: []u8,
    optional: ^int,
    child: Child,
    lookup: map[string]string,
    external: rawptr,
}

primary :: proc(p: ^Packet, allocator := context.allocator) {
    if p.title_owned { delete(p.title, allocator) }
}

alternate :: proc(p: ^Packet, allocator := context.allocator) {
    if p.title_owned { delete(p.title, allocator) }
}

construct :: proc(flag: bool, external: rawptr, allocator := context.allocator) {
    a, b: Packet
    a.title = strings.clone("first", allocator)
    a.title_owned = true
    b.title = "borrowed"
    a.view = transmute([]u8)a.title
    b.external = external
    if flag { a.optional = new(int, allocator); free(a.optional, allocator) }
    a.child.text = strings.clone("nested", allocator)
    delete(a.child.text, allocator)
    a.lookup = make(map[string]string, allocator)
    a.lookup[strings.clone("key", allocator)] = strings.clone("value", allocator)
    for key, value in a.lookup {
        delete(key, allocator)
        delete(value, allocator)
    }
    delete(a.lookup)
    if flag { primary(&a, allocator) } else { alternate(&a, allocator) }
    primary(&b, allocator)
}

run :: proc(flag: bool, external: rawptr) {
    construct(flag, external, runtime.heap_allocator())
}

Pair :: struct { data: string }
fresh :: proc() -> string { return strings.clone("from one site", runtime.heap_allocator()) }
two_instances :: proc() {
    released, retained: Pair
    released.data = fresh()
    retained.data = fresh()
    delete(released.data, runtime.heap_allocator())
    _ = len(retained.data)
}

Directory :: struct { children: [dynamic]Child }

Heap_Cell :: struct { ptr: ^int }
initialize :: proc(c: ^Heap_Cell, allocator := context.allocator) { c.ptr = new(int, allocator) }
two_funders :: proc() {
    one, two: Heap_Cell
    initialize(&one, runtime.heap_allocator())
    initialize(&two, context.temp_allocator)
    free(one.ptr, runtime.heap_allocator())
}

from_literal :: proc() {
    p := Packet{lookup=map[string]string{strings.clone("literal key")=strings.clone("literal value")}}
    for k,v in p.lookup { delete(k); delete(v) }
    delete(p.lookup)
}

from_same_factory :: proc() {
    p: Packet
    p.lookup = make(map[string]string, runtime.heap_allocator())
    p.lookup[fresh()] = fresh()
    for key, _ in p.lookup { delete(key, runtime.heap_allocator()) }
    delete(p.lookup)
}

with_static_members :: proc() {
    labels := map[string]string{"id"="fixed"}
    p := Packet{lookup=labels}
    delete(p.lookup)
}

Labels :: struct { items: [dynamic]string }
fill_list :: proc() {
    l := Labels{items=[dynamic]string{"literal",strings.clone("owned",runtime.heap_allocator())}}
    delete(l.items[1], runtime.heap_allocator())
    delete(l.items)
}

Envelope :: struct { packet: Packet }
copy_child :: proc() {
    original := Child{text="before replacement"}
    original.text = "replacement"
    copied := Packet{child=original}
    direct := Envelope{packet=Packet{child=Child{text=strings.clone("enclosed")}}}
    delete(direct.packet.child.text)
    _ = copied.child.text
}
