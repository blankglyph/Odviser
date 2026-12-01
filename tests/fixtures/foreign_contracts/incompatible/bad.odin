package incompatible

foreign import external "system:test.lib"
foreign external {
    SDL_malloc :: proc(size:f32) -> rawptr ---
    SDL_free :: proc(address:rawptr) -> i32 ---
    sqlite3_prepare_v2 :: proc(db:rawptr, text:cstring, size:f32, out:^^int, tail:^cstring) -> i32 ---
    sqlite3_finalize :: proc(stmt:^i32) -> i32 ---
}
@(default_calling_convention="odin",link_prefix="SDL_")
foreign external {
    realloc :: proc(address:rawptr, size:uint) -> rawptr ---
}
incompatible :: proc(db:rawptr) {
    p:=SDL_malloc(1)
    SDL_free(p)
    stmt:^int
    sqlite3_prepare_v2(db,"SELECT 1",-1,&stmt,nil)
    sqlite3_finalize(nil)
    realloc(nil,8)
}
