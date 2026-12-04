package main

import "base:runtime"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

Temporary_Test_Project :: struct { t:^testing.T, path:string }

// A disposable project under the OS temporary directory. It is removed when
// the test passes and kept for inspection when the test fails.
test_project_path :: proc(t:^testing.T,name:="test") -> string {
    path:=e.temporary_project_path(name)
    heap:=runtime.heap_allocator()
    project:=new(Temporary_Test_Project,heap)
    project^={t,strings.clone(path,heap)}
    // The runner reads its cleanup list after the test returns, so the list
    // cannot live in an arena the test destroys first.
    context.allocator=heap
    testing.cleanup(t,proc(data:rawptr) {
        project:=(^Temporary_Test_Project)(data)
        if testing.failed(project.t) { log.warnf("Kept the failed test's project: %s",project.path) }
        else {
            // The test's own allocators may already be released at this point.
            context=runtime.default_context()
            _=os.remove_all(project.path)
        }
        heap:=runtime.heap_allocator()
        delete(project.path,heap); free(project,heap)
    },project)
    return path
}
