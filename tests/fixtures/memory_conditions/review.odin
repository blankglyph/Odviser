package memory_conditions

release_if :: proc(p:^int, owned:=false) {
    if owned { free(p) }
}

forward :: proc(p:^int, borrowed:bool) {
    release_if(owned=!borrowed, p=p)
}

borrowing :: proc() {
    p:=new(int)
    release_if(p,false)
    p^=1
    free(p)
}

dropped :: proc() {
    p:=new(int)
    forward(p,true)
    p^=2
}

owned :: proc() {
    p:=new(int)
    forward(p,false)
    p^=3
    free(p)
}

unknown :: proc(flag:bool) {
    p:=new(int)
    release_if(p,flag)
    p^=4
}

correlated :: proc(flag:bool) {
    p:=new(int)
    release_if(p,flag)
    if !flag { p^=5; free(p) }
}

early :: proc(p:^int, borrowed:bool) {
    if borrowed { return }
    free(p)
}

via_pointer :: proc() {
    release:=early
    live:=new(int)
    release(live,true)
    freed:=new(int)
    release(freed,false)
    _=live^
    _=freed^
}

default_argument :: proc() {
    p:=new(int)
    release_if(p)
    p^=6
}

compile_branches :: proc() {
    p:=new(int)
    when false { free(p); p^=7; free(p) }
    when ENABLED { release_if(p,true) }
    p^=8
    free(p)
    ENABLED :: #config(ENABLE_RELEASE,false)
}

target :: proc() {
    p:=new(int)
    when ODIN_OS==.Windows && ODIN_ARCH==.amd64 {
        release_if(p,true)
    } else when ODIN_OS==.Linux {
        defer free(p)
    }
    p^=9
}

choose_value :: proc() {
    p:=new(int) when ODIN_OS==.Windows else new_clone(4)
    free(p)
}

when ODIN_OS==.Linux {
    platform_release :: proc(p:^int) { free(p) }
} else {
    platform_release :: proc(p:^int) { _=p }
}

platform_caller :: proc() {
    p:=new(int)
    platform_release(p)
    p^=10
}

alternative :: proc(p:^int, first, second:bool) {
    if first { free(p) } else if second { free(p) }
}

compound :: proc(flag:bool) {
    a:=new(int)
    b:=new(int)
    c:=new(int)
    alternative(a,false,true)
    alternative(b,false,false)
    alternative(c,flag,!flag)
}

opaque_build :: proc($T:typeid) {
    p:=new(int)
    when size_of(T)==4 { free(p) }
    p^=11
}

switch_release :: proc(p:^int, owned:bool) {
    switch owned {
    case true: free(p)
    case false:
    }
}

loop_release :: proc(p:^int, owned:bool) {
    for owned { free(p); break }
}

other_guards :: proc() {
    a:=new(int)
    b:=new(int)
    switch_release(a,false)
    loop_release(b,true)
}

possible_double :: proc(flag:bool) {
    p:=new(int)
    release_if(p,flag)
    free(p)
    p^=12
}

free_and_answer :: proc(p:^int) -> bool { free(p); return true }

short_circuit :: proc(flag:bool) {
    a:=new(int)
    b:=new(int)
    _=false && free_and_answer(a)
    _=flag && free_and_answer(b)
}

range_release :: proc(p:^int, data:[]byte) {
    for _ in data { free(p); break }
}

range_caller :: proc(data:[]byte) {
    p:=new(int)
    range_release(p,data)
}

when false {
    inactive_proc :: proc() {
        p:=new(int)
        free(p)
        p^=13
        free(p)
    }
}
