package engine

import "base:intrinsics"
import "base:runtime"
import "core:strconv"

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
