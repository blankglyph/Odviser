package main

import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"
import e "../engine"

// Resolve the longest existing prefix by handle so short names and drive
// aliases cannot disguise a managed folder, even for a brand new output.
output_identity :: proc(path:string,destination:bool)->(string,string) {
    invalid :: "Cannot verify the Windows output path."
    if strings.has_prefix(path,"\\\\?\\") || strings.has_prefix(path,"\\\\.\\") { return "",invalid }
    for c,i in path {
        if c==':' && i!=1 { return "","Output cannot target a Windows alternate data stream." }
        if (c=='.' || c==' ') && (i+1==len(path) || path[i+1]=='\\' || path[i+1]=='/') { return "",invalid }
    }
    prefix:=path
    for {
        handle:=win.CreateFileW(win.utf8_to_wstring(prefix),0,win.FILE_SHARE_READ|win.FILE_SHARE_WRITE|win.FILE_SHARE_DELETE,
                                nil,win.OPEN_EXISTING,win.FILE_FLAG_BACKUP_SEMANTICS|win.FILE_FLAG_OPEN_REPARSE_POINT,nil)
        if handle==win.INVALID_HANDLE_VALUE {
            code:=win.GetLastError()
            if code!=win.ERROR_FILE_NOT_FOUND && code!=win.ERROR_PATH_NOT_FOUND { return "",invalid }
            parent:=filepath.dir(prefix)
            if parent==prefix { return "",invalid }
            prefix=parent
            continue
        }
        defer win.CloseHandle(handle)
        info:win.BY_HANDLE_FILE_INFORMATION
        if !win.GetFileInformationByHandle(handle,&info) || info.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT!=0 { return "",invalid }
        if destination && prefix==path {
            if info.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY!=0 { return "","Output must be a file." }
            if info.nNumberOfLinks!=1 { return "","Output cannot replace a file with multiple hard links." }
        }
        size:=win.GetFinalPathNameByHandleW(handle,nil,0,0)
        if size==0 { return "",invalid }
        buf:=make([]u16,size,context.temp_allocator)
        n:=win.GetFinalPathNameByHandleW(handle,cstring16(raw_data(buf)),size,0)
        if n==0 || n>=size { return "",invalid }
        full,err:=win.wstring_to_utf8(win.wstring(raw_data(buf)),int(n),context.temp_allocator)
        if err!=nil { return "",invalid }
        if strings.has_prefix(full,"\\\\?\\UNC\\") { full=e.cat("\\\\",full[8:]) }
        else if strings.has_prefix(full,"\\\\?\\") { full=full[4:] }
        return e.join_path(full,strings.trim_left(path[len(prefix):],"\\/")),""
    }
}
