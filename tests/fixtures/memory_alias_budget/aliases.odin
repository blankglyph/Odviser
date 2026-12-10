package alias_budget

long_alias :: proc(original, other:^int) {
    a := original
    b := a
    c := b
    d := c
    f := d
    g := f
    h := g
    i := h
    j := i
    k := j
    l := k
    m := l
    n := m
    free(n)
    n = other
    free(n)
}
