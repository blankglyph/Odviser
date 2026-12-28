#+build windows
package main

import win "core:sys/windows"
import e "../engine"

// A requested path may contain 8.3 names (including in TEMP). Expand just
// those aliases before comparing with the path returned by the file handle.
// Resolving the request through another handle could follow a redirection.
navigation_path_matches :: proc(requested,actual:string) -> bool {
    if e.same_path(requested,actual) { return true }
    short:=win.utf8_to_wstring(requested,context.temp_allocator)
    size:=win.GetLongPathNameW(short,nil,0)
    if size==0 { return false }
    buf:=make([]u16,size,context.temp_allocator)
    n:=win.GetLongPathNameW(short,win.wstring(raw_data(buf)),size)
    if n==0 || n>=size { return false }
    expanded,err:=win.utf16_to_utf8(buf[:n],context.temp_allocator)
    return err==nil && e.same_path(expanded,actual) && e.validate_plain_path(requested)==""
}
