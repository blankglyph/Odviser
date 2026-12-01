package returned_storage

import "core:strings"

Row :: struct { language, title: string }

batch :: proc(count: int) -> []Row {
    rows := make([]Row, count)
    for i in 0..<count {
        rows[i] = {
            language = strings.clone("language") or_else "",
            title = strings.clone("title") or_else "",
        }
    }
    return rows
}

clean_row :: proc(row: ^Row) {
    delete(row.language)
}

consumer :: proc(count: int) {
    rows := batch(count)
    for &row in rows { clean_row(&row) }
    delete(rows)
    // Only the language field was released. Dropping the backing loses title.
}

diagnostic :: proc() -> (bool, string) {
    return false, strings.clone("diagnostic") or_else ""
}

transaction :: proc(failed: bool) -> string {
    _, earlier := diagnostic()
    if failed {
        _, _ = diagnostic()
        return earlier
    }
    delete(earlier)
    return ""
}

heap_caller :: proc(failed: bool) {
    message := transaction(failed)
    delete(message)
}

scratch_caller :: proc(failed: bool) {
    context.allocator = context.temp_allocator
    _ = transaction(failed)
}

fresh :: proc() -> ^int { return new(int) }
two_discards :: proc() {
    _ = fresh()
    _ = fresh()
}

aliases :: proc() -> (^int, ^int) {
    p := new(int)
    return p, p
}
keep_alias :: proc() {
    _, live := aliases()
    free(live)
}
