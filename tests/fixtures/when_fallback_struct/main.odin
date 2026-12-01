package when_fallback_struct

State :: enum { Ready, Done }
Sample_Map :: map[string]int
observe :: proc(i:int) {}
read_number :: proc() -> int { return 7 }
tuple :: proc() -> (i32, string, bool) { return 2, "two", true }
replacement :: proc() -> (i32, string) { return 3, "three" }
error_pair :: proc() -> (int, rawptr) { return 0, nil }
status :: proc() -> bool { return true }

fallbacks :: proc(m: Sample_Map, key:string, box:any) {
    lookup := m[key] or_else read_number()
    pair, text := tuple() or_else replacement()
    result := error_pair() or_else -1
    assertion := box.(State) or_else .Ready
    checked := error_pair() or_else panic("missing")
    status() or_else panic("failed")
    contents := #load("absent.txt", string) or_else "empty"
}

on_platform :: proc() -> int {
    defer observe(0)
    when ODIN_OS == .Windows {
        value := 1
        defer observe(value)
    } else when ODIN_OS == .Linux {
        value := 2
    } else {
        value := 3
    }
    defer observe(4)
    return value
}

on_type :: proc($T:typeid) -> int {
    when T == int { choice := 1 } else { choice := 2 }
    return choice
}

on_config :: proc() -> int {
    when Feature { result := 1 } else { result := 2 }
    Feature :: #config(ODVISER_TEST_FEATURE, false)
    return result
}

structures :: proc() {
    first: Record
    Record :: struct #packed {
        x, y: i16,
        state: State,
        items: []struct { count: int },
    }
    row := Record{state = .Ready}
    positional := Record{1, 2, .Done, nil}
    state := row.state
    width := first.x
    anonymous := struct { offset: u32 }{offset=2}
    offset := anonymous.offset
    Wrapped :: struct { using record: Record }
    wrapped: Wrapped
    promoted := wrapped.state
    empty :: struct {}
}
