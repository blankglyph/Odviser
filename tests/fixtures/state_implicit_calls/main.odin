package state_implicit_calls

touch :: proc(p:^int) { _ = p^ }
finish :: proc(p:^int) { p^ = 42 }

// odviser:readonly p
@(deferred_in=finish)
begin :: proc(p:^int) { _ = p^ }

// odviser:readonly p
implicit_cleanup :: proc(p:^int) { begin(p) }

// odviser:readonly p, q
snapshot :: proc(p,q:^int) {
    local := p
    begin(local)
    local = q
}

finish_address :: proc(slot:^^int) { slot^^ = 42 }
@(deferred_in_by_ptr=finish_address)
watch :: proc(p:^int) { _ = p^ }

// odviser:readonly p, q
rebound :: proc(p,q:^int) {
    local := q
    watch(local)
    local = p
}

@(deferred_in=touch)
borrow :: proc(p:^int) { _ = p^ }

// odviser:readonly p
pure_cleanup :: proc(p:^int) { borrow(p) }

@(deferred_out=finish)
identity :: proc(p:^int) -> ^int { return p }

// odviser:readonly p
discard_result :: proc(p:^int) { _ = identity(p) }

finish_both :: proc(a,b,result:^int) { a^ += 1; result^ += 1 }
@(deferred_in_out=finish_both)
pair :: proc(first,second:^int) -> ^int { return second }

// odviser:readonly p, q
named :: proc(p,q:^int) { _ = pair(second=q,first=p) }

// odviser:readonly p
local_shadow :: proc(p:^int) {
    touch(p)
    touch :: proc(p:^int) { p^ = 42 }
}

// odviser:readonly p
sibling_call :: proc(p:^int) {
    call(p)
    call :: proc(p:^int) { touch(p) }
    touch :: proc(p:^int) { p^ = 42 }
}

// odviser:readonly p
local_cleanup :: proc(p:^int) {
    call(p)
    @(deferred_in=touch)
    call :: proc(p:^int) { _ = p^ }
    touch :: proc(p:^int) { p^ = 42 }
}

// odviser:readonly p
alias_shadow :: proc(p:^int) {
    touch(p)
    touch :: finish
}

// odviser:readonly p
builtin_shadow :: proc(p:^int) {
    len(p)
    len :: proc(p:^int) { p^ = 42 }
}

// odviser:readonly p
local_read :: proc(p:^int) {
    finish(p)
    finish :: proc(p:^int) { _ = p^ }
    finish(p)
}

// odviser:readonly p
scoped :: proc(p:^int) {
    {
        finish :: proc(p:^int) { _ = p^ }
        finish(p)
    }
    finish(p)
}

// odviser:readonly p
conditional_local :: proc(p:^int) {
    when size_of(int)==8 {
        touch :: proc(p:^int) { p^ = 42 }
    } else {
        touch :: proc(p:^int) { _ = p^ }
    }
    touch(p)
}
