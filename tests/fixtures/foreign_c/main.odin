package demo

import names "symbols"

foreign import demo "unit.o"

@(link_prefix="api_")
foreign demo {
    run :: proc(value:i32) -> i32 ---
    @(link_name=names.ENTRY)
    alternate :: proc(value:i32) -> i32 ---
}

@(link_suffix="_run")
foreign demo {
    api :: proc(value:i32) -> i32 ---
}

reported:bool

@(export, link_name="odin_report")
report :: proc "c" (value:i32) {
    reported = value == 41
}

main :: proc() {
    a := run(41)
    b := alternate(41)
    c := api(41)
    assert(a == 42 && b == 42 && c == 42 && reported)
}
