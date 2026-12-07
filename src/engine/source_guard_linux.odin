package engine

import "core:strings"
import linux "core:sys/linux"
Source_Guard :: struct { fd:linux.Fd, root_watch:linux.Wd, opened,incomplete:bool }

guard_directory :: proc(g:^Source_Guard,path:string,project_root:=false) {
    if g==nil || g.incomplete { return }
    if !g.opened {
        fd,err:=linux.inotify_init1({.NONBLOCK,.CLOEXEC})
        if err!=nil { g.incomplete=true; return }
        g.fd=fd; g.opened=true
    }
    wd,err:=linux.inotify_add_watch(g.fd,strings.clone_to_cstring(path,context.temp_allocator),
        {.CREATE,.DELETE,.MODIFY,.MOVED_FROM,.MOVED_TO,.DELETE_SELF,.MOVE_SELF,.ONLYDIR})
    if err!=nil { g.incomplete=true; return }
    if project_root { g.root_watch=wd }
}

guard_changed :: proc(g:^Source_Guard) -> bool {
    if !g.opened { return false }
    // The first cache save creates .odviser in the watched project root.
    // Ignore only that directory creation, never other events queued with it.
    storage:[1024]u32 = ---
    buffer:=transmute([]u8)storage[:]
    for _ in 0..<8 {
        n,err:=linux.read(g.fd,buffer)
        if err==.EAGAIN { return false }
        if err!=nil { destroy_source_guard(g); g.incomplete=true; return true }
        for offset:=0; offset<n; {
            if n-offset<size_of(linux.Inotify_Event) { return true }
            event:=cast(^linux.Inotify_Event)&buffer[offset]
            if event.wd!=g.root_watch || event.mask!={.CREATE,.ISDIR} { return true }
            offset+=size_of(linux.Inotify_Event)
            end:=offset+int(event.len)
            if end>n || strings.trim_right(string(buffer[offset:end]),"\x00")!=".odviser" { return true }
            offset=end
        }
    }
    return true // A busy watch must not block the UI or skip an unseen edit.
}

destroy_source_guard :: proc(g:^Source_Guard) {
    if g.opened { linux.close(g.fd) }
    g^={}
}
