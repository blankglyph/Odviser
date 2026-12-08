package memory_return_limit

// Repeated equivalent choices preserve the outcome. Only keep decides
// whether the actual argument reaches free. The other path leaks it.
select_ptr :: proc(p: ^int, keep, flag: bool) -> ^int {
    a := keep ? p : nil
    b := flag ? a : a
    c := flag ? b : b
    d := flag ? c : c
    e := flag ? d : d
    f := flag ? e : e
    g := flag ? f : f
    h := flag ? g : g
    return h
}
maybe_free :: proc(keep, flag: bool) {
    p := new(int)
    free(select_ptr(p, keep, flag))
}
