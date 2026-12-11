package guard_order

// Static input only. The two guards are independent in each procedure.
first :: proc(p: ^int, a, b: bool) {
    if a { free(p) }
    if b { p^ = 3 }
}
second :: proc(p: ^int, a, b: bool) {
    if a { free(p) }
    if b { p^ = 3 }
}
third :: proc(p: ^int, a, b: bool) {
    if a { free(p) }
    if b { p^ = 3 }
}
fourth :: proc(p: ^int, a, b: bool) {
    if a { free(p) }
    if b { p^ = 3 }
}
case_0 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_1 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_2 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_3 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_4 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_5 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_6 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_7 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_8 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_9 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_10 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_11 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_12 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
case_13 :: proc(p: ^int, a, b: bool) { if a { free(p) }; if b { p^ = 3 } }
