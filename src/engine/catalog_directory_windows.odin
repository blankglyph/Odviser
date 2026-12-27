package engine

import win "core:sys/windows"

// WIN32_FIND_DATA already contains everything indexing needs. A general os.File_Info
// also opens every child to query its inode, including non-source assets.
read_catalog_directory :: proc(path:string,children:^[dynamic]string,job:^Job,ignore:^Git_Ignore,markdown_paths:^[dynamic]string=nil) -> (pkg:Catalog_Package_Files) {
    pkg.path=path
    data:win.WIN32_FIND_DATAW
    handle:=win.FindFirstFileW(win.utf8_to_wstring(join_path(path,"*")),&data)
    if handle==win.INVALID_HANDLE_VALUE {
        pkg.read_failed=win.GetLastError()!=win.ERROR_FILE_NOT_FOUND
        return
    }
    defer win.FindClose(handle)
    for {
        if job!=nil && is_stopping(job) { return }
        attributes:=data.dwFileAttributes
        link:=attributes & win.FILE_ATTRIBUTE_REPARSE_POINT!=0 && win.IsReparseTagNameSurrogate(data.dwReserved0)
        if !link && attributes & win.FILE_ATTRIBUTE_DEVICE==0 {
            name_buffer:[1024]u8
            name:=win.wstring_to_utf8(name_buffer[:],cstring16(raw_data(data.cFileName[:])))
            size:=i64(data.nFileSizeHigh)<<32 | i64(data.nFileSizeLow)
            catalog_directory_entry(&pkg,children,name,attributes & win.FILE_ATTRIBUTE_DIRECTORY!=0,size,win.FILETIME_as_unix_nanoseconds(data.ftLastWriteTime),markdown_paths,ignore)
        }
        if !win.FindNextFileW(handle,&data) {
            pkg.read_failed=win.GetLastError()!=win.ERROR_NO_MORE_FILES
            break
        }
    }
    return
}
