package sample

import "core:mem"

retained :: proc(a:mem.Allocator) {
    p:=new(int,a)
    _=p^
}

pending :: proc(a:mem.Allocator)->^int {
    return new(int,a)
}

skipped :: proc(enabled:bool,a:mem.Allocator) {
    if enabled { p:=new(int,a); _=p^ }
}

rejected :: proc(p:^int, tracker:mem.Allocator) {
    free(p,tracker)
}

balanced :: proc(a:mem.Allocator) {
    p:=new(int,a)
    free(p,a)
}

same_line :: proc(a:mem.Allocator) {
    first:=new(int,a); second:=new(int,a)
    free(first,a); free(second,a)
}
