package desktop

import sdl "vendor:sdl3"

// All texture operations stay on the UI thread. A link can close a document
// between command generation and presentation, so retire textures after flush.
diagram_texture :: proc(pixels:rawptr,w,h:i32) -> rawptr {
    texture:=sdl.CreateTexture(state.renderer,.RGBA32,.STATIC,w,h)
    if texture==nil { return nil }
    if !sdl.UpdateTexture(texture,nil,pixels,w*4) {
        sdl.DestroyTexture(texture)
        return nil
    }
    _=sdl.SetTextureScaleMode(texture,.LINEAR)
    return texture
}

draw_diagram :: proc(texture:rawptr,r:Rectangle) {
    flush()
    dst:=sdl.FRect{r.x*state.scale,r.y*state.scale,r.width*state.scale,r.height*state.scale}
    _=sdl.RenderTexture(state.renderer,(^sdl.Texture)(texture),nil,&dst)
}

retire_diagram :: proc(texture:rawptr) {
    if texture!=nil { append(&state.retired_diagrams,(^sdl.Texture)(texture)) }
}

release_diagrams :: proc() {
    for texture in state.retired_diagrams { sdl.DestroyTexture(texture) }
    clear(&state.retired_diagrams)
}
