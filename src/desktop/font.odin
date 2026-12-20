package desktop

import "base:runtime"
import "core:math"
import "core:strings"
import sdl "vendor:sdl3"
import ttf "vendor:sdl3/ttf"

Font :: ^Font_Face
Font_Face :: struct {
    base: ^ttf.Font,
    sizes: map[i32]^Font_Size,
}
Font_Size :: struct {
    font: ^ttf.Font,
    runs: map[string]Text_Run,
    key_bytes:int,
}
Text_Run :: struct { width,height:i32, text:^ttf.Text }
fonts: [dynamic]Font

open_font :: proc(path:string)->Font {
    face:=ttf.OpenFont(strings.clone_to_cstring(path,context.temp_allocator),16)
    return register_font(face)
}
styled_font :: proc(regular:Font,style:ttf.FontStyleFlags)->Font {
    face:=ttf.CopyFont(regular.base)
    if face==nil { return regular }
    ttf.SetFontStyle(face,style)
    return register_font(face)
}
fallback_font :: proc()->Font {
    data :: #load("fonts/NotoSans-Regular.ttf", []u8)
    stream:=sdl.IOFromConstMem(raw_data(data),len(data))
    if stream==nil { return nil }
    return register_font(ttf.OpenFontIO(stream,true,16))
}
register_font :: proc(face:^ttf.Font)->Font {
    context.allocator=runtime.default_context().allocator
    if face==nil { return nil }
    f:=new(Font_Face)
    f.base=face; f.sizes=make(map[i32]^Font_Size)
    append(&fonts,f)
    return f
}
clear_runs :: proc(size:^Font_Size) {
    for key,run in size.runs {
        if run.text!=nil { ttf.DestroyText(run.text) }
        delete(key,runtime.default_context().allocator)
    }
    clear(&size.runs)
    size.key_bytes=0
}
destroy_fonts :: proc() {
    for f in fonts {
        for _,size in f.sizes {
            clear_runs(size); delete(size.runs); ttf.CloseFont(size.font)
            free(size,runtime.default_context().allocator)
        }
        delete(f.sizes); ttf.CloseFont(f.base); free(f,runtime.default_context().allocator)
    }
    delete(fonts)
}
font_size :: proc(f:Font,height:f32)->^Font_Size {
    if f==nil { return nil }
    pixels:=clamp(i32(height*state.scale+0.5),1,256)
    if value,ok:=f.sizes[pixels]; ok { return value }
    face:=ttf.CopyFont(f.base)
    if face==nil { return nil }
    _=ttf.SetFontSize(face,f32(pixels)*0.88)
    context.allocator=runtime.default_context().allocator
    result:=new(Font_Size)
    result.font=face; result.runs=make(map[string]Text_Run)
    f.sizes[pixels]=result
    return result
}
text_run :: proc(size:^Font_Size,s:string)->^Text_Run {
    if run,ok:=&size.runs[s]; ok { return run }
    // Bound both distinct labels and copied source bytes at each zoom size.
    if len(size.runs)>=2048 || size.key_bytes>512*1024 { clear_runs(size) }
    run:Text_Run
    _=ttf.GetStringSize(size.font,raw_data(s),uint(len(s)),&run.width,&run.height)
    key:=strings.clone(s,runtime.default_context().allocator)
    size.runs[key]=run
    size.key_bytes+=len(s)
    return &size.runs[key]
}
measure :: proc(f:Font,s:string,height:f32)->Vector2 {
    if s=="" { return {} }
    size:=font_size(f,height)
    if size==nil { return {} }
    run:=text_run(size,s)
    return Vector2{f32(run.width),f32(run.height)}/state.scale
}
draw_text :: proc(f:Font,s:string,p:Vector2,height:f32,c:Color) {
    if s=="" { return }
    size:=font_size(f,height)
    if size==nil { return }
    run:=text_run(size,s)
    if run.text==nil { run.text=ttf.CreateText(state.text_engine,size.font,raw_data(s),uint(len(s))) }
    if run.text!=nil {
        flush()
        _=ttf.SetTextColor(run.text,c.r,c.g,c.b,c.a)
        // Cached glyphs are rasterized in physical pixels. Fractional origins
        // can distort them as the canvas pans, so round after display scaling.
        x,y:=math.round(p.x*state.scale),math.round(p.y*state.scale)
        _=ttf.DrawRendererText(run.text,x,y)
    }
}

// Ask the shaper for a UTF-8 prefix in one pass. A width of zero means
// unbounded to SDL, whereas the Markdown wrapper needs an empty first row.
measure_prefix :: proc(f:Font,s:string,height:f32,width:i32) -> int {
    if width<=0 || s=="" { return 0 }
    size:=font_size(f,height)
    if size==nil { return -1 }
    length:uint
    pixels:=max(1,i32(f32(width)*state.scale))
    if !ttf.MeasureString(size.font,raw_data(s),uint(len(s)),pixels,nil,&length) { return -1 }
    return int(length)
}
