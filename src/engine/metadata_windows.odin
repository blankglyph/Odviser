package engine

import "core:fmt"
import "core:os"
import win "core:sys/windows"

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
