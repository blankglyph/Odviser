package transfers

import "core:mem"

Cell :: struct { p:^int }
saved: ^int

identity :: proc(p:^int)->^int { return p }
generic :: proc(p:^$T)->^T { return p }
mutual_a :: proc(p:^int, n:int)->^int {
    if n<=0 { return p }
    return mutual_b(p,n-1)
}
mutual_b :: proc(p:^int, n:int)->^int { return mutual_a(p,n-1) }
recursive :: proc(p:^int, n:int)->^int {
    if n==0 { return p }
    return recursive(p,n-1)
}
Callback :: proc(p:^int)->^int
invoke :: proc(p:^int, f:Callback)->^int { return f(p) }
make_a :: proc()->^int { return identity(new(int)) }
make_b :: proc()->^int { return identity(new(int)) }
make_generic :: proc()->^int { return generic(new(int)) }
make_other :: proc()->^int { return generic(new(int)) }
make_c :: proc()->^int { return mutual_a(new(int),3) }
make_d :: proc()->^int { return mutual_a(new(int),4) }
make_e :: proc()->^int { return invoke(new(int),identity) }
make_f :: proc()->^int { return invoke(new(int),identity) }
make_g :: proc()->^int { return recursive(new(int),2) }
make_h :: proc()->^int { return recursive(new(int),3) }

release_cell :: proc(c:^Cell, release:bool) {
    if release { free(identity(c.p)) }
}
save :: proc(p:^int) { saved=identity(p) }
pass_allocator :: proc(a:mem.Allocator)->mem.Allocator { return a }
custom :: proc(a,b:mem.Allocator) {
    x:=new(int,pass_allocator(a))
    y:=new(int,pass_allocator(b))
    free(x,a)
    free(y,b)
}

mixed :: proc(flag:bool) {
    a:=make_a(); free(a)
    b:=make_b(); free(b)
    c:=make_c(); free(c)
    d:=make_d(); free(d)
    e:=make_e(); free(e)
    f:=make_f(); free(f)
    g:=make_g(); free(g)
    h:=make_h(); free(h)
    i:=make_generic(); free(i)
    j:=make_other(); free(j)
    left:=Cell{p=make_a()}
    right:=Cell{p=make_b()}
    release_cell(&left,flag)
    release_cell(&right,!flag)
    save(make_c())
    dropped:=make_d()
    via_e:=make_e()
    via_f:=make_f()
    via_g:=make_g()
    via_h:=make_h()
    via_i:=make_generic()
    via_j:=make_other()
    _=dropped^+via_e^+via_f^+via_g^+via_h^+via_i^+via_j^
}
