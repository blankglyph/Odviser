package sample

import "core:mem"
import "core:strings"
import types "api"
import lib "../memory_type_library"

direct :: proc(source: mem.Allocator) -> ^int { return new(int, source) }
through_alias :: proc(source: types.Pool) -> ^int { return new(int, source) }
compare :: proc(pool: types.Pool) {
    free(direct(pool), pool)
    free(through_alias(pool), pool)
}

from_library :: proc(pool: types.Pool) {
    a := lib.bytes(pool)
    b := lib.packet(pool)
    delete(a, pool)
    delete(b, pool)
}

Allocator :: struct { count: int }
unrelated :: proc(value: Allocator) -> ^int { return new(int) }
nominal :: proc(value: types.Different) -> ^int { return new(int) }
pointer :: proc(value: ^mem.Allocator) -> ^int { return new(int) }

Kit :: struct { data: string, owned: bool }
Parcel :: struct { payload: string, dispose: types.Switch }
Renamed :: struct { page: string, ready: types.Switch }
Envelope :: struct { message: types.Content, complete: types.Switch }
Letter :: Envelope

clear_kit :: proc(v: ^Kit) { if v.owned { delete(v.data) } }
clear_parcel :: proc(v: ^Parcel) { if v.dispose { delete(v.payload) } }
clear_renamed :: proc(v: ^Renamed) { if v.ready { delete(v.page) } }
observe :: proc(v: ^Renamed) { if v.ready { _ = len(v.page) } }
clear_letter :: proc(v: ^Letter) { if v.complete { delete(v.message) } }

standard :: proc() { v := Kit{data=strings.clone("one"), owned=true}; clear_kit(&v) }
aliased :: proc() { v := Parcel{payload=strings.clone("two"), dispose=true}; clear_parcel(&v) }
renamed :: proc() { v := Renamed{page=strings.clone("three"), ready=true}; clear_renamed(&v) }
unchanged :: proc() { v := Renamed{page=strings.clone("four"), ready=true}; observe(&v) }
wrapped :: proc() { v := Letter{message=strings.clone("five"), complete=true}; clear_letter(&v) }
