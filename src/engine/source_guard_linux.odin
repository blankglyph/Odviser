package engine

import "core:strings"
import linux "core:sys/linux"
Source_Guard :: struct { fd:linux.Fd, opened,incomplete:bool }

guard_directory :: proc(g:^Source_Guard,path:string) {
    if g==nil || g.incomplete { return }
    if !g.opened {
        fd,err:=linux.inotify_init1({.NONBLOCK,.CLOEXEC})
        if err!=nil { g.incomplete=true; return }
        g.fd=fd; g.opened=true
    }
    _,err:=linux.inotify_add_watch(g.fd,strings.clone_to_cstring(path,context.temp_allocator),
        {.CREATE,.DELETE,.MODIFY,.MOVED_FROM,.MOVED_TO,.DELETE_SELF,.MOVE_SELF,.ONLYDIR})
    if err!=nil { g.incomplete=true }
}

guard_changed :: proc(g:^Source_Guard) -> bool {
    if !g.opened { return false }
    buffer:[4096]u8
    n,err:=linux.read(g.fd,buffer[:])
    if err!=nil && err!=.EAGAIN { destroy_source_guard(g); g.incomplete=true; return true }
    return n>0
}

destroy_source_guard :: proc(g:^Source_Guard) {
    if g.opened { linux.close(g.fd) }
    g^={}
}
