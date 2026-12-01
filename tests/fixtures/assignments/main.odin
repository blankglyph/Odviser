package assignments

consume_path :: proc(value:string) {}
consume_number :: proc(value:int) {}
uninitialized_locals :: proc() {
    scratch: [4]u8 = ---
    pending, ready: i16 = ---, 7
    zeroed: [4]u8
    scratch[0] = 1
}

pair :: proc() -> (int,int) { return 1,2 }

literal_assignments :: proc() -> int {
    var1 := 0
    var1 = 1
    var1 += 2
    return var1
}

parallel_assignments :: proc() -> int {
    a,b := pair()
    a,b = b,a
    return a+b
}

branch_assignments :: proc(input:string) -> string {
    data_root := input
    if data_root=="" { data_root="." }
    consume_path(data_root)
    return data_root
}

nested_assignments :: proc(first,second:bool) {
    value := 0
    if first {
        if second { value=1 } else { value=2 }
    } else { value=3 }
    consume_number(value)
}

terminal_branch :: proc(first,second:bool) -> int {
    value := 0
    if first {
        if second { return 1 }
        value=2
    }
    consume_number(value)
    return value
}
