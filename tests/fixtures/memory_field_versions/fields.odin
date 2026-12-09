package memory_field_versions

Cell :: struct { p:^int, unrelated:int }
Pair :: struct { first,second:Cell }

touch :: proc(c:^Cell) { c.unrelated+=1 }
assign :: proc(c:^Cell,p:^int) { c.p=p }
forward :: proc(c:^Cell,p:^int) { assign(c,p) }

// Two identical field declarations in distinct embedded records. Only
// the first object is released, regardless of the control path.
embedded :: proc(flag:bool) {
    pair:Pair
    pair.first.p=new(int)
    pair.second.p=new(int)
    if flag { touch(&pair.second) } else { touch(&pair.first) }
    free(pair.first.p)
}

// The alias replaces one field without releasing the old pointer.
replace :: proc() {
    c:Cell
    c.p=new(int)
    alias:=&c
    alias.p=new(int)
    free(c.p)
}

separate_calls :: proc() {
    a,b:Cell
    forward(&a,new(int))
    forward(&b,new(int))
    free(a.p)
    free(b.p)
}

conditional :: proc(flag:bool) {
    a:Cell
    a.p=new(int)
    if flag { free(a.p) }
}
