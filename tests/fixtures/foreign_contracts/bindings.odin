package bindings

import s "vendor:sdl3"
import h "types"

foreign import sql "system:sqlite3.lib"
foreign import media "system:SDL3.lib"
Slot :: h.Output

foreign sql {
    sqlite3_prepare_v2 :: proc(db:rawptr, text:cstring, size:i32, out:^^h.Statement, tail:^cstring) -> i32 ---
    sqlite3_finalize :: proc(stmt:^h.Statement) -> i32 ---
}
@(link_prefix="sqlite3_")
foreign sql {
    prepare_v2 :: proc(db:rawptr, text:cstring, size:i32, out:^^h.Statement, tail:^cstring) -> i32 ---
    finalize :: proc(stmt:^h.Statement) -> i32 ---
    @(link_name="sqlite3_prepare_v2")
    open_query :: proc(db:rawptr, text:cstring, size:i32, out:^^h.Statement, tail:^cstring) -> i32 ---
    @(link_name="sqlite3_finalize")
    close_query :: proc(stmt:^h.Statement) -> i32 ---
}
foreign sql {
    @(link_name="sqlite3_prepare_v2")
    acquire :: proc(db:rawptr, text:cstring, size:i32, destination:Slot, tail:^cstring) -> i32 ---
    @(link_name="sqlite3_finalize")
    finish :: proc(item:h.Handle) -> i32 ---
}
foreign media {
    @(link_name=h.ALLOCATE)
    get_bytes :: proc(count:h.Bytes) -> rawptr ---
    @(link_name="SDL_free")
    put_bytes :: proc(address:rawptr) ---
    SDL_free_later :: proc(address:rawptr) ---
}

original :: proc(db:rawptr) {
    stmt:^h.Statement
    if sqlite3_prepare_v2(db,"SELECT 1",-1,&stmt,nil)==0 && stmt!=nil { sqlite3_finalize(stmt) }
}
explicit :: proc(db:rawptr) {
    stmt:^h.Statement
    if open_query(db,"SELECT 1",-1,&stmt,nil)==0 && stmt!=nil { close_query(stmt) }
}
prefixed :: proc(db:rawptr) {
    stmt:^h.Statement
    if prepare_v2(db,"SELECT 1",-1,&stmt,nil)==0 && stmt!=nil { finalize(stmt) }
}
aliased :: proc(db:rawptr) {
    stmt:h.Handle
    if acquire(destination=&stmt,tail=nil,size=-1,text="SELECT 1",db=db)==0 && stmt!=nil { finish(item=stmt) }
}
omitted :: proc(db:rawptr) {
    stmt:h.Handle
    acquire(db,"SELECT 1",-1,&stmt,nil)
}
packaged :: proc() { p:=s.malloc(8); s.free(p) }
local :: proc() { p:=get_bytes(8); put_bytes(address=p) }

SDL_free :: proc(p:rawptr) { _=p }
project :: proc() { p:=get_bytes(8); SDL_free(p) }
unknown :: proc(p:rawptr) { SDL_free_later(p) }
