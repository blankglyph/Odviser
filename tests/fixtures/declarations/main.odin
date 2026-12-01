package declaration_fixture

Record :: struct { value: i32 }
consume :: proc(value: i32) {}
mutate :: proc(value: ^i32) { value^ = 42 }
consume_record :: proc(value: ^Record) {}

declaration_view :: proc() {
    local: i32
    consume(local)
    mutate(&local)
    consume(local)
    initialized := 7
    consume(initialized)
    typed_initialized: i32 = 9
    consume(typed_initialized)
    record: Record
    consume_record(&record)
    if true {
        local: i32
        mutate(&local)
        consume(local)
    }
    consume(local)
}
