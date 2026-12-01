package boundaries

import SDL "vendor:sdl3"
import TTF "vendor:sdl3/ttf"
import lib "../library"
import "core:strings"
import "core:unicode/utf8"

foreign import c "system:c"
foreign c { opaque :: proc(p: rawptr) --- }

source_calls :: proc() {
    p := lib.create()
    same := lib.initialize(p)
    lib.finish(same)
    data := make([]byte, 8)
    view := lib.tail(data)
    _ = view[0]
    delete(data)
}
source_dangling :: proc() {
    data := make([]byte, 8)
    view := lib.tail(data)
    delete(data)
    _ = view[0]
}
unknown_effect :: proc() {
    value := new(int)
    opaque(value)
}
partial :: proc(renderer: ^SDL.Renderer) {
    surface := SDL.CreateSurface(16, 16, .RGBA32)
    if surface == nil { return }
    texture := SDL.CreateTextureFromSurface(renderer, surface)
    if texture == nil { SDL.DestroySurface(surface); return }
    SDL.DestroyTexture(texture)
    SDL.DestroySurface(surface)
}
partial_drop :: proc(renderer: ^SDL.Renderer) {
    surface := SDL.CreateSurface(16, 16, .RGBA32)
    if surface == nil { return }
    texture := SDL.CreateTextureFromSurface(renderer, surface)
    if texture == nil { return }
    SDL.DestroyTexture(texture)
    SDL.DestroySurface(surface)
}
consume_stream :: proc(bytes: []byte, close: bool) {
    stream := SDL.IOFromConstMem(raw_data(bytes), uint(len(bytes)))
    if stream == nil { return }
    surface := SDL.LoadBMP_IO(src=stream, closeio=close)
    if !close { SDL.CloseIO(stream) }
    if surface != nil { SDL.DestroySurface(surface) }
}
double_close :: proc(bytes: []byte) {
    stream := SDL.IOFromConstMem(raw_data(bytes), uint(len(bytes)))
    if stream == nil { return }
    surface := SDL.LoadBMP_IO(stream, true)
    SDL.CloseIO(stream)
    if surface != nil { SDL.DestroySurface(surface) }
}
font_handoff :: proc(stream: ^SDL.IOStream) {
    font := TTF.OpenFontIO(stream, true, 12)
    if font == nil { return }
    TTF.CloseFont(font)
}
font_bad_close :: proc(stream: ^SDL.IOStream) {
    font := TTF.OpenFontIO(stream, true, 12)
    if font == nil { return }
    SDL.CloseIO(stream)
    TTF.CloseFont(font)
}
font_retained :: proc(stream: ^SDL.IOStream) {
    font := TTF.OpenFontIO(stream, false, 12)
    if font != nil { TTF.CloseFont(font) }
    SDL.CloseIO(stream)
}
resize :: proc() {
    old := SDL.malloc(8)
    if old == nil { return }
    next := SDL.realloc(old, 0)
    if next == nil { SDL.free(old); return }
    SDL.free(next)
}
borrowed_surface :: proc(win: ^SDL.Window) {
    pixels := SDL.GetWindowSurface(win)
    if pixels != nil { _ = pixels.w }
}
wrong_domain :: proc() {
    p := SDL.malloc(16)
    if p != nil { free(p) }
}

borrowed_bad_destroy :: proc(win: ^SDL.Window) {
    surface := SDL.GetWindowSurface(win)
    if surface != nil { SDL.DestroySurface(surface) }
}
resize_failure :: proc() {
    old := SDL.malloc(16)
    if old == nil { return }
    alias := (^byte)(old)
    next := SDL.realloc(old, 32)
    if next == nil { alias^ = 4; SDL.free(old); return }
    alias^ = 5
    SDL.free(next)
}
font_owned_input :: proc(data: []byte) {
    stream := SDL.IOFromConstMem(raw_data(data), uint(len(data)))
    if stream == nil { return }
    font := TTF.OpenFontIO(stream, true, 12)
    if font != nil { TTF.CloseFont(font) }
}

Stmt :: struct {}
foreign c {
    @(link_name="sqlite3_prepare_v2")
    compile_query :: proc(db: rawptr, sql: cstring, n: i32, output: ^^Stmt, rest: ^cstring) -> i32 ---
    @(link_name="sqlite3_finalize")
    finish_query :: proc(st: ^Stmt) -> i32 ---
}
query :: proc(db: rawptr, text: cstring) {
    stmt: ^Stmt
    rc := compile_query(output=&stmt, db=db, sql=text, n=-1, rest=nil)
    if rc != 0 { return }
    if stmt == nil { return }
    finish_query(stmt)
}
zero_query :: proc(db: rawptr) {
    stmt: ^Stmt
    compile_query(db, "", 0, &stmt, nil)
    finish_query(stmt)
}

resize_fresh :: proc() {
    p := SDL.realloc(nil, 0)
    if p != nil { SDL.free(p) }
}

trim_read :: proc() {
    owned := strings.clone(" words ")
    trimmed := strings.trim_space(owned)
    _, _ = utf8.decode_rune_in_string(trimmed)
    delete(owned)
}
opaque_operand :: proc() {
    supplied := new(int)
    independent := lib.allocate_after_call(supplied)
    free(independent)
}

opaque_view :: proc() {
    backing := make([]byte, 4)
    view := lib.tail(backing)
    opaque(raw_data(view))
}
