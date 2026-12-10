package engine

import "core:fmt"
import "core:os"
import win "core:sys/windows"

Directory_Handle :: struct { native:win.HANDLE, id:win.FILE_ID_INFO }

open_root_handle :: proc(path:string,writing:bool) -> Directory_Handle {
    share:=u32(win.FILE_SHARE_READ | win.FILE_SHARE_WRITE)
    if !writing { share|=win.FILE_SHARE_DELETE }
    flags :: win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT
    // A zero-access handle does not enforce Windows delete sharing.
    access:=u32(win.FILE_LIST_DIRECTORY) if writing else u32(win.FILE_READ_ATTRIBUTES)
    h:=win.CreateFileW(win.utf8_to_wstring(path,context.temp_allocator),access,share,nil,win.OPEN_EXISTING,flags,nil)
    if h==win.INVALID_HANDLE_VALUE { return {} }
    info:win.BY_HANDLE_FILE_INFORMATION
    id:win.FILE_ID_INFO
    if !win.GetFileInformationByHandle(h,&info) ||
       info.dwFileAttributes & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT)!=win.FILE_ATTRIBUTE_DIRECTORY ||
       !win.GetFileInformationByHandleEx(h,.FileIdInfo,&id,size_of(id)) || id.FileId=={} {
        win.CloseHandle(h)
        return {}
    }
    return {h,id}
}

close_directory_handle :: proc(h:Directory_Handle) { if h.native!=nil { win.CloseHandle(h.native) } }

same_directory_handle :: proc(a,b:Directory_Handle) -> bool {
    return a.native!=nil && b.native!=nil && a.id==b.id
}

publish_missing_metadata :: proc(tmp,path:string,require_new:bool) -> string {
    if win.MoveFileExW(win.utf8_to_wstring(tmp),win.utf8_to_wstring(path),0) { return "" }
    code:=win.GetLastError()
    if code==win.ERROR_ALREADY_EXISTS || code==win.ERROR_FILE_EXISTS {
        return "Metadata appeared while saving. Reopen the project." if require_new else ""
    }
    return fmt.aprintf("Cannot restore %s (Windows error %d)",path,code)
}

// Released on close. The lock file itself is never replaced.
lock_metadata_file :: proc(file:^os.File) -> bool {
    offset:win.OVERLAPPED
    return bool(win.LockFileEx(win.HANDLE(os.fd(file)),win.LOCKFILE_EXCLUSIVE_LOCK,0,1,0,&offset))
}

resolve_temporary_directory :: proc(directory:string) -> string { return directory }

try_lock_memory_cache :: proc(file:^os.File)->bool {
    offset:win.OVERLAPPED
    return bool(win.LockFileEx(win.HANDLE(os.fd(file)),win.LOCKFILE_EXCLUSIVE_LOCK|win.LOCKFILE_FAIL_IMMEDIATELY,0,1,0,&offset))
}
