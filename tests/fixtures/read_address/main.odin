package read_address

Record :: struct { value: i32 }
mutate :: proc(value:^i32) { value^ = 42 }
observe :: proc(value:i32) {}
indirect :: proc(value:^^i32) {}

address_view :: proc() {
    local:i32 = 7
    mutate(&local)
    observe(local)
    pointer:^i32 = nil
    indirect(&pointer)
    record := Record{value=9}
    items := [2]i32{10,11}
    mutate(&record.value)
    mutate(&items[0])
}
