#+feature dynamic-literals
package ownership

import "core:strings"
import "core:mem"

Entry :: struct { text, extra: string }
Holder :: struct { kept, cleared, both, pair, returned: Entry, first, second: string, lookup:map[string]string }

fresh :: proc() -> string { return strings.clone("same constructor") }
release_text :: proc(e: ^Entry) { delete(e.text) }

store_entries :: proc(held: ^Holder) {
    held.kept = Entry{text=strings.clone("retained")}
    unrelated := Entry{text=strings.clone("unrelated")}
    delete(unrelated.text)

    local := Entry{text=strings.clone("released via alias")}
    held.cleared = local
    release_text(&local)

    held.both = Entry{text=strings.clone("one released"), extra=strings.clone("one retained")}
    delete(held.both.text)

    held.first = fresh()
    held.second = fresh()
    delete(held.second)

    held.pair = Entry{text=fresh(), extra=fresh()}
    delete(held.pair.text)

    held.returned = make_entry()
    delete(held.returned.text)

    held.lookup = make(map[string]string)
    k := strings.clone("held key")
    held.lookup[k] = strings.clone("held value")
    for key in held.lookup { delete(key) }
    delete(held.lookup)
}

make_entry :: proc() -> Entry {
    return Entry{text=strings.clone("returned member")}
}

use_holder :: proc() {
    h: Holder
    store_entries(&h)
}

keys_only :: proc() {
    m := make(map[string]string)
    k := strings.clone("key only")
    v := strings.clone("value retained")
    m[k] = v
    for key in m { delete(key) }
}

values_only :: proc() {
    m: map[string]string
    m[strings.clone("zero key one")] = strings.clone("zero value one")
    m[strings.clone("zero key two")] = strings.clone("zero value two")
    for _, value in m { delete(value) }
    delete(m)
}

backing_only :: proc() {
    m := map[string]string{strings.clone("literal key") = strings.clone("literal value")}
    delete(m)
}

return_map :: proc() -> map[string]string {
    m := make(map[string]string)
    m[strings.clone("returned key")] = strings.clone("returned value")
    return m
}

read_map :: proc() {
    m := return_map()
    delete(m["returned key"])
    delete(m)
}

record_keys :: proc() {
    key := new(Entry)
    key.text = strings.clone("key member")
    value := new(Entry)
    value.text = strings.clone("value member")
    m := make(map[^Entry]^Entry)
    m[key] = value
    for k in m { delete(k.text); free(k) }
    delete(m)
}

removed_value :: proc() {
    m: map[string]string
    map_insert(&m, strings.clone("removed key"), strings.clone("removed value"))
    _, value := delete_key(&m, "removed key")
    delete(value)
    delete(m)
}

Names :: distinct map[string]string
named_map :: proc() {
    m: Names = {strings.clone("named key") = strings.clone("named value")}
    key, _ := delete_key(&m, "named key")
    delete(key)
    delete(m)
}

allocator_map :: proc() {
    m := make(map[mem.Allocator]mem.Allocator)
    m[context.allocator] = context.temp_allocator
    for k,v in m {
        from_key := new(int,k)
        from_value := new(int,v)
        free(from_key,k)
        _ = from_value
    }
    delete(m)
}

nested_map :: proc() {
    inner := make(map[string]string)
    inner[strings.clone("inner key")] = strings.clone("inner value")
    outer := make(map[string]map[string]string)
    outer[strings.clone("outer key")] = inner
    for _, m in outer {
        for k in m { delete(k) }
        delete(m)
    }
    delete(outer)
}
