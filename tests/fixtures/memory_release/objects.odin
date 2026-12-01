package memory_release

import "core:mem"
import "core:strings"

// Fields belong to the value they were allocated for, not to the type.
Entry :: struct {
    text: string,
}

entry_temp :: proc() -> Entry {
    return Entry{text = strings.clone("temp", context.temp_allocator)}
}

entry_heap :: proc() -> ^Entry {
    entry := new(Entry)
    entry.text = strings.clone("heap")
    return entry
}

entry_free :: proc(entry: ^Entry) {
    delete(entry.text)
    free(entry)
}

entries :: proc() {
    scratch := entry_temp()
    _ = len(scratch.text)
    owned := entry_heap()
    entry_free(owned)
}

// Only `kept` is freed. Its text is released; `dropped.text` is not, even
// though both are Entry.text.
entries_partial :: proc() {
    kept := new(Entry)
    kept.text = strings.clone("kept")
    dropped := new(Entry)
    dropped.text = strings.clone("dropped")
    entry_free(kept)
    _ = dropped
}

// The same field of two values is released once each.
entry_pair :: proc() {
    left := new(Entry)
    right := new(Entry)
    left.text = strings.clone("left")
    right.text = strings.clone("right")
    delete(left.text)
    delete(right.text)
    free(left)
    free(right)
}

// A field of a known value freed with context.allocator instead of the arena.
Holder :: struct {
    buffer: []u8,
}

holder_mismatch :: proc(arena: ^mem.Dynamic_Arena) {
    holder: Holder
    holder.buffer = make([]u8, 8, mem.dynamic_arena_allocator(arena))
    delete(holder.buffer)
}

// Reassigning a field between two releases is not a double release.
Snapshot :: struct {
    language: string,
}

snapshot_update :: proc(value: string, override: bool) {
    snapshot: Snapshot
    snapshot.language = strings.clone(value)
    delete(snapshot.language)
    snapshot.language = strings.clone(value)
    if override {
        delete(snapshot.language)
        snapshot.language = strings.clone("override")
    }
    delete(snapshot.language)
}

// An allocator parameter nothing in the project supplies is unknown, so a
// release with it is not reported as a mismatch.
release_with :: proc(allocator: mem.Allocator) {
    entry := new(Entry)
    entry.text = strings.clone("text")
    delete(entry.text, allocator)
    free(entry)
}
