package engine

import "base:runtime"
import "core:strings"
import win "core:sys/windows"

// Windows cancels pending notifications when the issuing thread exits.
// Begin on the editor thread before the job starts. Each root needs one
// outstanding read regardless of how many packages it contains.
Source_Guard :: struct {
    roots:[dynamic]^Directory_Read,
    incomplete,scope:bool,
}
Directory_Read :: struct {
    path:string,
    handle:win.HANDLE,
    io:win.OVERLAPPED,
    data:[4096]u32,
}

arm_directory :: proc(r:^Directory_Read,scope:bool) -> bool {
    mask :: win.FILE_NOTIFY_CHANGE_FILE_NAME | win.FILE_NOTIFY_CHANGE_DIR_NAME |
            win.FILE_NOTIFY_CHANGE_SIZE | win.FILE_NOTIFY_CHANGE_LAST_WRITE
    r.io={}
    return bool(win.ReadDirectoryChangesW(r.handle,&r.data,size_of(r.data),!scope,mask,nil,&r.io,nil))
}

guard_covers :: proc(g:^Source_Guard,path:string) -> bool {
    context.allocator=context.temp_allocator
    for r in g.roots { if path_is_within(r.path,path) { return true } }
    return false
}

watch_root :: proc(g:^Source_Guard,path:string) {
    if path=="" || guard_covers(g,path) { return }
    share :: win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE
    flags :: win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OVERLAPPED
    h:=win.CreateFileW(win.utf8_to_wstring(path,context.temp_allocator),win.FILE_LIST_DIRECTORY,share,nil,win.OPEN_EXISTING,flags,nil)
    if h==win.INVALID_HANDLE_VALUE { return }
    context.allocator=runtime.heap_allocator()
    r:=new(Directory_Read); r.handle=h
    if !arm_directory(r,g.scope) { win.CloseHandle(h); free(r); return }
    r.path=strings.clone(path)
    append(&g.roots,r)
}

guard_directory :: proc(g:^Source_Guard,path:string,project_root:=false) {
    if g!=nil && !g.incomplete && !guard_covers(g,path) { g.incomplete=true }
}

directory_changed :: proc(r:^Directory_Read,bytes:u32,scope:bool) -> bool {
    // A zero-length completion means the change buffer overflowed.
    if bytes==0 { return true }
    data:=cast([^]u8)&r.data
    for offset:=u32(0); offset<bytes; {
        event:=cast(^win.FILE_NOTIFY_INFORMATION)&data[offset]
        name,_:=win.utf16_to_utf8_alloc((cast([^]u16)&event.FileName)[:event.FileNameLength/2])
        if scope {
            if strings.equal_fold(name,"analysis-exclusions.json") { return true }
        } else if name!=".odviser" && !strings.has_prefix(name,".odviser\\") && !strings.has_prefix(name,".git\\") {
            if event.Action!=win.FILE_ACTION_MODIFIED || strings.has_suffix(name,".odin") || strings.has_suffix(name,".gitignore") { return true }
        }
        if event.NextEntryOffset==0 { break }
        offset+=event.NextEntryOffset
    }
    return false
}

guard_changed :: proc(g:^Source_Guard) -> (changed:bool) {
    for r in g.roots {
        // The first completion may contain only cache writes. Drain queued
        // batches as well so they cannot mask a later source edit.
        for batch in 0..<8 {
            bytes:win.DWORD
            if !win.GetOverlappedResult(r.handle,&r.io,&bytes,false) {
                if win.GetLastError()==win.WSA_IO_INCOMPLETE { break }
                destroy_source_guard(g); g.incomplete=true; return true
            }
            if directory_changed(r,bytes,g.scope) || batch==7 { changed=true }
            if !arm_directory(r,g.scope) { destroy_source_guard(g); g.incomplete=true; return true }
        }
    }
    return
}

destroy_source_guard :: proc(g:^Source_Guard) {
    context.allocator=runtime.heap_allocator()
    for r in g.roots {
        win.CancelIoEx(r.handle,&r.io)
        bytes:win.DWORD
        win.GetOverlappedResult(r.handle,&r.io,&bytes,true)
        win.CloseHandle(r.handle)
        delete(r.path); free(r)
    }
    delete(g.roots); g^={}
}
