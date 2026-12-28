package acceptance

import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"

@test
portable_odin_root_lookup :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)

    root := test_root(t, "portable-odin")
    install := e.join_path(root, "Odin install")
    override := e.join_path(root, "collections")
    bin := e.join_path(root, "bin")
    for path in ([]string{install, override}) {
        for name in ([]string{"base", "core", "vendor"}) {
            testing.expect(t, os.make_directory_all(e.join_path(path, name)) == nil)
        }
    }
    testing.expect(t, os.make_directory_all(bin) == nil)
    exe := "odin.exe" if ODIN_OS == .Windows else "odin"
    compiler := e.join_path(install, exe)
    // No executable tool is needed to discover the collections.
    testing.expect(t, os.write_entire_file(compiler, "") == nil)
    // Windows can expand the short name in TEMP when resolving a file handle.
    // Compare the directories themselves, including for the PATH lookup.
    expected := e.open_root_handle(install, false)
    defer e.close_directory_handle(expected)
    for found in ([]string{e.portable_odin_root("", "", install), e.portable_odin_root(compiler, "", "")}) {
        actual := e.open_root_handle(found, false)
        defer e.close_directory_handle(actual)
        testing.expectf(t, e.same_directory_handle(actual, expected), "Got %q, expected %q", found, install)
    }
    testing.expect(t, e.same_path(e.portable_odin_root(compiler, override, ""), override))
    testing.expect_value(t, e.portable_odin_root("./odin", "", install), "")
    testing.expect_value(t, e.portable_odin_root("", "", override), "")

    when ODIN_OS != .Windows {
        link := e.join_path(bin, "odin")
        testing.expect(t, os.symlink("../Odin install/odin", link) == nil)
        testing.expect(t, os.symlink(link, e.join_path(bin, "custom")) == nil)
        testing.expect(t, e.same_path(e.portable_odin_root(link, "", ""), install))
        testing.expect(t, e.same_path(e.portable_odin_root("", "", bin), install))
        testing.expect(t, e.same_path(e.portable_odin_root("custom", bin, bin), install))
        testing.expect(t, e.same_path(e.portable_odin_root("", override, bin), override))
        testing.expect(t, os.symlink("missing", e.join_path(bin, "broken")) == nil)
        testing.expect_value(t, e.portable_odin_root("broken", "", bin), "")
    }
}
