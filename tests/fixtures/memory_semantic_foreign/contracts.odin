package contracts

// Type-check only. No foreign library is linked or called.
foreign import library "system:c"
foreign library {
    opaque :: proc(p: rawptr) ---
    SDL_malloc :: proc(size: uint) -> rawptr ---
    SDL_free :: proc(p: rawptr) ---
}

unknown :: proc() {
    p := new(int)
    opaque(p)
}

paired :: proc() {
    p := SDL_malloc(32)
    SDL_free(p)
}
