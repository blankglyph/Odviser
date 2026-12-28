#+build windows
package main

import "core:mem"
import "core:os"
import win "core:sys/windows"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    @test
    navigation_reads_windows_short_names :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena)
        defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t,"source-alias")
        if !testing.expect(t,os.make_directory_all(root)==nil) { return }
        file:=e.join_path(root,"source with spaces.odin")
        other:=e.join_path(root,"other.odin")
        source :: "package sample\n"
        if !testing.expect(t,os.write_entire_file(file,source)==nil && os.write_entire_file(other,"")==nil) { return }

        // Volumes with 8.3 names disabled can return the original path.
        path:=win.utf8_to_wstring(file)
        size:=win.GetShortPathNameW(path,nil,0)
        if !testing.expect(t,size>0) { return }
        buf:=make([]u16,size)
        n:=win.GetShortPathNameW(path,win.wstring(raw_data(buf)),size)
        if !testing.expect(t,n>0 && n<size) { return }
        short,err:=win.utf16_to_utf8(buf[:n])
        if !testing.expect(t,err==nil) { return }
        data,failure:=read_navigation_source(short,context.allocator)
        testing.expectf(t,failure=="" && string(data)==source,"Reading %q failed: %s",short,failure)
        testing.expect(t,!navigation_path_matches(short,other))
    }
}
