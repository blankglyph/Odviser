package dataflow

import paths "lib"

first_nonempty_path :: proc(paths: []string) -> string {
    for path in paths {
        if path != "" { return path }
    }
    return ""
}

consume :: proc(executable: string) {}
consume_pair :: proc(value: string, found: bool) {}

resolve :: proc(value: string) -> (resolved: string, found: bool) {
    return value, true
}

pass_through :: proc(value: string) -> string { return value }

type_edges :: proc(text: string, table: map[string]bool) -> u8 {
    byte_value := text[0]
    for character, offset in text { _ = character; _ = offset }
    for key, item in table { _ = key; _ = item }
    return byte_value
}

main :: proc() {
    selected_path := first_nonempty_path([]string{paths.normalize("worker.exe"), "worker"})
    consume(selected_path)
    if true {
        selected_path := "fallback"
        consume(selected_path)
    }
    consume(selected_path)
    resolved, found := resolve(selected_path)
    _ = resolved
    _ = found
    consume_pair(resolve(selected_path))
    defer consume(selected_path)
}
