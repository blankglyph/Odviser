package tile

import grain "../grain"

run :: proc(flag: bool) {
    slab := grain.acquire(flag)
    free(slab)
}

mixed :: proc(flag: bool) {
    original := new(int)
    result := grain.choose(original, flag)
    free(result)
}

read_window :: proc(bytes: []byte, flag: bool) {
    data := grain.window(bytes, flag)
    _ = len(data)
}

forwarded :: proc(flag: bool) {
    owned := new(int)
    same := grain.alias(owned, flag)
    grain.dispose(flag, same)
}

conditional :: proc(flag: bool) {
    owned := new(int)
    grain.maybe_dispose(owned, flag)
}

unknown :: proc() {
    result := grain.opaque()
    _ = result
}
