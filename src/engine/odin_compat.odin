package engine

import "base:intrinsics"
import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

ODVISER_PORTABLE :: #config(ODVISER_PORTABLE, false)

set_default_odin_root :: proc(config: ^Config) {
    if !os.is_directory(config.odin_root) {
        config.odin_root = default_odin_root(config.compiler)
    }
}

default_odin_root :: proc(compiler: string) -> string {
    when !ODVISER_PORTABLE {
        return ODIN_ROOT
    } else {
        allocator := context.allocator
        context.allocator = context.temp_allocator
        root := os.get_env("ODIN_ROOT", context.temp_allocator)
        if is_odin_collection_root(root) {
            return strings.clone(root, allocator)
        }

        name := compiler if compiler != "" else "odin"
        when ODIN_OS == .Windows {
            if filepath.ext(name) == "" { name = cat(name, ".exe") }
        }
        if os.is_absolute_path(name) {
            root = filepath.dir(name)
            if os.is_file(name) && is_odin_collection_root(root) {
                return strings.clone(root, allocator)
            }
            return ""
        }
        if filepath.base(name) != name { return "" }

        // Resolve installed collections without executing a project-supplied command.
        paths, err := os.split_path_list(os.get_env("PATH", context.temp_allocator), context.temp_allocator)
        if err != nil { return "" }
        for directory in paths {
            if is_odin_collection_root(directory) && os.is_file(join_path(directory, name)) {
                return strings.clone(directory, allocator)
            }
        }
        return ""
    }
}

is_odin_collection_root :: proc(path: string) -> bool {
    return os.is_absolute_path(path) && os.is_directory(join_path(path, "core")) &&
           os.is_directory(join_path(path, "base")) && os.is_directory(join_path(path, "vendor"))
}

// Odin dev-2026-12 changed runtime.Type_Info.variant to hold pointers.
RTTI_POINTER_VARIANTS :: intrinsics.type_is_variant_of(type_of(runtime.Type_Info{}.variant), ^runtime.Type_Info_Named)

strconv_unquote :: proc(s:string) -> (string,bool) {
    value,_,status:=strconv.unquote_string(s)
    // October returns a success flag. December returns an error union.
    when intrinsics.type_proc_return_type(type_of(strconv.unquote_string), 2)==bool {
        return value,status
    } else {
        return value,status==nil
    }
}
