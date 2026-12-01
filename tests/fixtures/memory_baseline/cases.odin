package baseline

Item :: struct { p: ^int }

release :: proc(p: ^int) { free(p) }
forward_release :: proc(p: ^int) { release(p) }

double_release :: proc() {
    p := new(int)
    forward_release(p)
    free(p)
}

balanced :: proc() {
    p := new(int)
    p^ = 1
    forward_release(p)
}

read_item :: proc(x: ^Item) -> int {
    return x.p^
}

dispose :: proc(x: ^Item) { free(x.p) }

sibling_calls :: proc() -> int {
    x := Item{p=new(int)}
    dispose(&x)
    return read_item(&x)
}

carried :: proc() {
    p := new(int)
    for i in 0..<2 {
        p^ = i
        if i == 0 { free(p) }
    }
}

last_only :: proc() {
    p: ^int
    for i in 0..<2 { p = new(int) }
    free(p)
}

balanced_iterations :: proc() {
    for i in 0..<2 {
        p := new(int)
        p^ = i
        free(p)
    }
}

maybe_release :: proc(p: ^int, flag: bool) {
    if flag { free(p) }
}

runtime_choice :: proc(flag: bool) {
    p := new(int)
    maybe_release(p, flag)
    p^ = 7
    if !flag { free(p) }
}
