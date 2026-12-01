package memory_release

import "core:fmt"
import "core:mem"
import "core:strings"

Item :: struct {
    name: string,
    tags: [dynamic]string,
}

Registry :: struct {
    items: [dynamic]^Item,
    title: string,
}

// Frees its parameter, so each call releases the argument.
item_destroy :: proc(item: ^Item) {
    delete(item.name)
    for tag in item.tags { delete(tag) }
    delete(item.tags)
    free(item)
}

// Returns heap memory without letting the caller choose an allocator.
item_make :: proc(name: string) -> ^Item {
    item := new(Item)
    item.name = strings.clone(name)
    append(&item.tags, strings.clone("new"))
    return item
}

released :: proc() {
    item := item_make("a")
    item_destroy(item)
    text := fmt.aprintf("%d", 1)
    defer delete(text)
    _ = len(text)
}

leaks :: proc() -> int {
    lost := strings.clone("lost")
    words: [dynamic]string
    // Deleting the array does not free the string inside it.
    append(&words, strings.clone("word"))
    delete(words)
    return len(lost)
}

elements_freed :: proc() {
    names: [dynamic]string
    append(&names, strings.clone("name"))
    for n in names { delete(n) }
    delete(names)
}

use_after_free :: proc() {
    p := new(int)
    free(p)
    p^ = 1
}

use_after_destroy :: proc() {
    item := item_make("b")
    item_destroy(item)
    fmt.println(item.name)
}

double_free :: proc(flag: bool) {
    s := strings.clone("twice")
    if flag {
        delete(s)
    }
    delete(s)
}

// The release in the returning branch is not followed by the later code.
early_return :: proc(flag: bool) -> int {
    s := strings.clone("early")
    if flag {
        delete(s)
        return 0
    }
    n := len(s)
    delete(s)
    return n
}

wrong_allocator :: proc(arena: ^mem.Dynamic_Arena) {
    pool := mem.dynamic_arena_allocator(arena)
    s := strings.clone("arena string", pool)
    delete(s)
    t := strings.clone("arena text", pool)
    delete(t, pool)
}

registry_add :: proc(r: ^Registry, name: string) {
    append(&r.items, item_make(name))
    r.title = strings.clone(name)
}

registry_destroy :: proc(r: ^Registry) {
    for item in r.items { item_destroy(item) }
    delete(r.items)
    delete(r.title)
}

Note :: struct {
    key: string,
}

Export :: struct {
    notes: [dynamic]Note,
    title: string,
}

// Named results, a bare return, and memory in the second result.
export_build :: proc(name: string) -> (result: Export, message: string) {
    result.title = strings.clone(name)
    key := fmt.aprintf("key-%s", name)
    append(&result.notes, Note{key = key})
    message = strings.clone("built") or_else ""
    return
}

// Loop elements take the element type of [dynamic]Note.
export_destroy :: proc(export: ^Export) {
    for note in export.notes { delete(note.key) }
    delete(export.notes)
    delete(export.title)
}

// Writing through a pointer parameter reaches the caller's argument.
clone_into :: proc(destination: ^string, value: string) {
    copy := strings.clone(value)
    destination^ = copy
}

use_export :: proc() {
    built, message := export_build("x")
    defer delete(message)
    delete(built.title)
    clone_into(&built.title, "replaced")
    export_destroy(&built)
}

// A conversion from rawptr gives the pointer its record type.
export_callback :: proc(userdata: rawptr) {
    export := (^Export)(userdata)
    export.title = strings.clone("from callback")
}
