package engine

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:reflect"
import "core:path/filepath"
import "core:strings"
import "core:sync"

// The small subset of clang-c/Index.h used by the optional C scanner.
// Opaque handles never escape the scan. Even CXStrings must be copied.
CX_String :: struct { data:rawptr, flags:u32 }
CX_Cursor :: struct { kind,xdata:i32, data:[3]rawptr }
CX_Type :: struct { kind:i32, data:[2]rawptr }
CX_Location :: struct { ptrs:[2]rawptr, data:u32 }
CX_Range :: struct { ptrs:[2]rawptr, first,last:u32 }
CX_Token :: struct { data:[4]u32, ptr:rawptr }
CX_Visitor :: #type proc "c" (CX_Cursor,CX_Cursor,rawptr) -> u32
CX_Inclusion :: #type proc "c" (rawptr,^CX_Location,u32,rawptr)

Clang_API :: struct {
    __handle:dynlib.Library,
    getCString:proc "c" (CX_String) -> cstring,
    disposeString:proc "c" (CX_String),
    getClangVersion:proc "c" () -> CX_String,
    createIndex:proc "c" (i32,i32) -> rawptr,
    disposeIndex:proc "c" (rawptr),
    parseTranslationUnit:proc "c" (rawptr,cstring,[^]cstring,i32,rawptr,u32,u32) -> rawptr,
    disposeTranslationUnit:proc "c" (rawptr),
    getTranslationUnitCursor:proc "c" (rawptr) -> CX_Cursor,
    getTranslationUnitTargetInfo:proc "c" (rawptr) -> rawptr,
    TargetInfo_getTriple:proc "c" (rawptr) -> CX_String,
    TargetInfo_getPointerWidth:proc "c" (rawptr) -> i32,
    TargetInfo_dispose:proc "c" (rawptr),
    getNumDiagnostics:proc "c" (rawptr) -> u32,
    getDiagnostic:proc "c" (rawptr,u32) -> rawptr,
    getDiagnosticLocation:proc "c" (rawptr) -> CX_Location,
    getDiagnosticSeverity:proc "c" (rawptr) -> u32,
    getDiagnosticSpelling:proc "c" (rawptr) -> CX_String,
    disposeDiagnostic:proc "c" (rawptr),
    getInclusions:proc "c" (rawptr,CX_Inclusion,rawptr),
    visitChildren:proc "c" (CX_Cursor,CX_Visitor,rawptr) -> u32,
    getFileContents:proc "c" (rawptr,rawptr,^uint) -> [^]u8,
    getLocationForOffset:proc "c" (rawptr,rawptr,u32) -> CX_Location,
    getRange:proc "c" (CX_Location,CX_Location) -> CX_Range,
    tokenize:proc "c" (rawptr,CX_Range,^[^]CX_Token,^u32),
    disposeTokens:proc "c" (rawptr,[^]CX_Token,u32),
    getTokenExtent:proc "c" (rawptr,CX_Token) -> CX_Range,
    getTokenKind:proc "c" (CX_Token) -> u32,
    getFileName:proc "c" (rawptr) -> CX_String,
    getExpansionLocation:proc "c" (CX_Location,^rawptr,^u32,^u32,^u32),
    getCursorLocation:proc "c" (CX_Cursor) -> CX_Location,
    getCursorExtent:proc "c" (CX_Cursor) -> CX_Range,
    getRangeStart:proc "c" (CX_Range) -> CX_Location,
    getRangeEnd:proc "c" (CX_Range) -> CX_Location,
    getCursorSpelling:proc "c" (CX_Cursor) -> CX_String,
    getCursorUSR:proc "c" (CX_Cursor) -> CX_String,
    getCursorLinkage:proc "c" (CX_Cursor) -> u32,
    getCursorReferenced:proc "c" (CX_Cursor) -> CX_Cursor,
    isCursorDefinition:proc "c" (CX_Cursor) -> u32,
    getCursorType:proc "c" (CX_Cursor) -> CX_Type,
    getCanonicalType:proc "c" (CX_Type) -> CX_Type,
    getTypeSpelling:proc "c" (CX_Type) -> CX_String,
    getFunctionTypeCallingConv:proc "c" (CX_Type) -> u32,
    getNumArgTypes:proc "c" (CX_Type) -> i32,
    getArgType:proc "c" (CX_Type,u32) -> CX_Type,
    getResultType:proc "c" (CX_Type) -> CX_Type,
    isFunctionTypeVariadic:proc "c" (CX_Type) -> u32,
    Type_getSizeOf:proc "c" (CX_Type) -> i64,
}

clang_text :: proc(api:^Clang_API,text:CX_String) -> string {
    defer api.disposeString(text)
    return strings.clone(string(api.getCString(text)))
}

when ODIN_OS == .Windows {
    // Libclang can register thread cleanup callbacks that outlive a scan.
    // Keep one DLL reference until process exit, including after cancellation.
    @(private="file") windows_clang: Clang_API
    @(private="file") windows_clang_mutex: sync.Mutex
}

open_clang :: proc(api:^Clang_API) -> bool {
    when ODIN_OS == .Windows {
        sync.mutex_lock(&windows_clang_mutex)
        defer sync.mutex_unlock(&windows_clang_mutex)
        if windows_clang.__handle == nil && !load_clang(&windows_clang) { return false }
        api^ = windows_clang
        return true
    } else {
        return load_clang(api)
    }
}

close_clang :: proc(api:^Clang_API) {
    when ODIN_OS != .Windows { dynlib.unload_library(api.__handle) }
}

// Only a process-level override may select a library. Never load executable
// code from a project configuration or compilation database.
@(private="file")
load_clang :: proc(api:^Clang_API) -> bool {
    context.allocator=context.temp_allocator
    paths:[dynamic]string
    if path:=os.get_env("ODVISER_LIBCLANG",context.allocator); path!="" {
        if !os.is_absolute_path(path) { return false }
        append(&paths,path)
    } else {
        when ODIN_OS==.Windows {
            if base:=os.get_env("ProgramFiles",context.allocator); base!="" {
                append(&paths,join_path(base,"LLVM","bin","libclang.dll"))
            }
        } else when ODIN_OS==.Darwin {
            append(&paths,"libclang.dylib","/opt/homebrew/opt/llvm/lib/libclang.dylib")
        } else {
            append(&paths,"libclang.so")
            for v:=24; v>=14; v-=1 {
                append(&paths,fmt.aprintf("libclang.so.%d.1",v),fmt.aprintf("libclang-%d.so.1",v),
                    fmt.aprintf("libclang-%d.so.%d",v,v),fmt.aprintf("/usr/lib/llvm-%d/lib/libclang.so",v))
            }
        }
    }
    for path in paths {
        count,ok:=dynlib.initialize_symbols(api,path,"clang_")
        if ok && count==reflect.struct_field_count(Clang_API)-1 { return true }
        if api.__handle!=nil { dynlib.unload_library(api.__handle); api^={} }
    }
    return false
}

// Libclang may look relative to the application executable for stddef.h.
// Find matching resource headers without invoking a project-supplied driver.
clang_resource_dir :: proc(version:string) -> string {
    _,marker,rest:=strings.partition(version,"version ")
    if marker=="" { return "" }
    number,_,_:=strings.partition(rest," ")
    major,_,_:=strings.partition(number,".")
    if major=="" { return "" }
    bases:[dynamic]string
    if lib:=os.get_env("ODVISER_LIBCLANG",context.temp_allocator); lib!="" {
        append(&bases,join_path(filepath.dir(lib),"..","lib","clang"))
    }
    when ODIN_OS==.Windows {
        if base:=os.get_env("ProgramFiles",context.temp_allocator); base!="" {
            append(&bases,join_path(base,"LLVM","lib","clang"))
        }
    } else {
        append(&bases,"/usr/lib/clang",cat("/usr/lib/llvm-",major,"/lib/clang"),
            cat("/usr/lib/llvm/",major,"/lib/clang"),"/usr/local/lib/clang","/opt/homebrew/opt/llvm/lib/clang")
    }
    for base in bases {
        for name in ([2]string{major,number}) {
            dir:=join_path(base,name)
            if os.is_file(join_path(dir,"include","stddef.h")) { return dir }
        }
    }
    return ""
}
