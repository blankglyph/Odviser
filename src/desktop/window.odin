package desktop

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import sdl "vendor:sdl3"
import ttf "vendor:sdl3/ttf"

// Native window units, independent of the renderer's scale. The dimensions
// are the windowed size even when the current window is maximized.
Window_Placement :: struct { width,height:i32, maximized:bool }

Window_State :: struct {
    window: ^sdl.Window,
    renderer: ^sdl.Renderer,
    text_engine: ^ttf.TextEngine,
    target: ^sdl.Texture,
    retired_diagrams:[dynamic]^sdl.Texture,
    capture_frames: bool,
    placement:Window_Placement,
    width, height, pixels_w, pixels_h: i32,
    window_units: Vector2,
    scale: f32,
    quit, focused, cancelled: bool,
    tick: u64,
    cursor: [MouseCursor]^sdl.Cursor,
    mouse, delta: Vector2,
    pressed_at,released_at:[MouseButton]Vector2,
    press_clicks:[MouseButton]u8,
    mouse_modifiers:[MouseButton]Key_Modifiers,
    buttons, presses, releases: bit_set[MouseButton],
    keys, key_presses, key_releases: [512]bool,
    press_modifiers:[512]Key_Modifiers,
    wheel: Vector2,
    typed: strings.Builder,
}
state: Window_State
Key_Modifiers :: struct { ctrl,shift,alt:bool }
KeyboardKey :: sdl.Scancode
MouseCursor :: enum { DEFAULT, RESIZE_EW, RESIZE_NS, POINTER, TEXT }
MouseButton :: enum { LEFT, RIGHT, MIDDLE }

open_window :: proc(width,height:i32,title:cstring,capture_frames:bool,remembered:Maybe(Window_Placement)=nil) -> bool {
    context.allocator=runtime.default_context().allocator
    when ODIN_OS==.Windows {
        // Use the executable's icon group for both native window icon sizes.
        _=sdl.SetHint(sdl.HINT_WINDOWS_INTRESOURCE_ICON,"101")
        _=sdl.SetHint(sdl.HINT_WINDOWS_INTRESOURCE_ICON_SMALL,"101")
    }
    if !sdl.Init({.VIDEO}) { fmt.eprintln(sdl.GetError()); return false }
    if !ttf.Init() { fmt.eprintln(sdl.GetError()); sdl.Quit(); return false }
    w,h:=width,height
    maximized:=false
    if saved,ok:=remembered.?; ok && min(saved.width,saved.height)>0 {
        w,h=saved.width,saved.height
        maximized=saved.maximized
        usable:sdl.Rect
        if sdl.GetDisplayUsableBounds(sdl.GetPrimaryDisplay(),&usable) && min(usable.w,usable.h)>0 {
            w,h=min(w,usable.w),min(h,usable.h)
        }
    }
    if !sdl.CreateWindowAndRenderer(title,w,h,{.RESIZABLE,.HIGH_PIXEL_DENSITY},&state.window,&state.renderer) {
        fmt.eprintln(sdl.GetError()); ttf.Quit(); sdl.Quit(); return false
    }
    when ODIN_OS!=.Windows {
        pixels :: #load("icons/Odviser.png", []u8)
        if stream:=sdl.IOFromConstMem(raw_data(pixels),len(pixels)); stream!=nil {
            if icon:=sdl.LoadPNG_IO(stream,true); icon!=nil {
                _=sdl.SetWindowIcon(state.window,icon)
                sdl.DestroySurface(icon)
            }
        }
    }
    state.retired_diagrams=make([dynamic]^sdl.Texture,allocator=runtime.heap_allocator())
    state.text_engine=ttf.CreateRendererTextEngine(state.renderer)
    if state.text_engine==nil { fmt.eprintln(sdl.GetError()); close_window(); return false }
    state.capture_frames=capture_frames
    state.focused=true
    strings.builder_init(&state.typed)
    vertices=make([dynamic]sdl.Vertex)
    fonts=make([dynamic]Font)
    _=sdl.SetRenderDrawBlendMode(state.renderer,{.BLEND})
    _=sdl.StartTextInput(state.window)
    state.placement={width=w,height=h}
    update_size()
    if maximized {
        _=sdl.MaximizeWindow(state.window)
        _=sdl.SyncWindow(state.window)
        update_size()
    }
    state.tick=sdl.GetTicksNS()
    return true
}
close_window :: proc() {
    when ODIN_OS==.Linux { close_folder_picker() }
    destroy_fonts()
    for cursor in state.cursor { if cursor!=nil { sdl.DestroyCursor(cursor) } }
    strings.builder_destroy(&state.typed)
    delete(vertices)
    release_diagrams()
    delete(state.retired_diagrams)
    if state.target!=nil { sdl.DestroyTexture(state.target) }
    if state.text_engine!=nil { ttf.DestroyRendererTextEngine(state.text_engine) }
    sdl.DestroyRenderer(state.renderer)
    sdl.DestroyWindow(state.window)
    ttf.Quit()
    sdl.Quit()
    state={}
}
update_size :: proc() {
    ww,wh,pw,ph:i32
    if sdl.GetWindowSize(state.window,&ww,&wh) && min(ww,wh)>0 {
        flags:=sdl.GetWindowFlags(state.window)
        if .MINIMIZED not_in flags {
            state.placement.maximized=.MAXIMIZED in flags
            if !state.placement.maximized { state.placement.width=ww; state.placement.height=wh }
        }
    }
    _=sdl.GetRenderOutputSize(state.renderer,&pw,&ph)
    if min(ww,wh,pw,ph)<=0 { return }
    state.scale=sdl.GetWindowDisplayScale(state.window)
    if state.scale<=0 { state.scale=1 }
    state.width=i32(math.round(f32(pw)/state.scale))
    state.height=i32(math.round(f32(ph)/state.scale))
    state.window_units={f32(pw)/f32(ww)/state.scale,f32(ph)/f32(wh)/state.scale}
    state.pixels_w,state.pixels_h=pw,ph
}
window_placement :: proc() -> Window_Placement {
    if state.window!=nil { update_size() }
    return state.placement
}
display_scale :: proc()->f32 { return state.scale }
window_width :: proc() -> i32 { return state.width }
window_height :: proc() -> i32 { return state.height }
set_window_size :: proc(w,h:i32) {
    _=sdl.SetWindowSize(state.window,i32(math.round(f32(w)/state.window_units.x)),i32(math.round(f32(h)/state.window_units.y)))
    _=sdl.SyncWindow(state.window)
    update_size()
}
window_handle :: proc() -> rawptr { return sdl.GetPointerProperty(sdl.GetWindowProperties(state.window),sdl.PROP_WINDOW_WIN32_HWND_POINTER,nil) }
request_close :: proc() { state.quit=true }
close_requested :: proc() -> bool { return state.quit }
cancel_close :: proc() { state.quit=false }

show_startup_error :: proc(message:string) {
    _=sdl.ShowSimpleMessageBox({.ERROR},"Odviser could not open the project",
                               strings.clone_to_cstring(message,context.temp_allocator),nil)
}

confirm_discard_changes :: proc(reason:string) -> bool {
    if state.window==nil { return false }
    message:=strings.concatenate({reason,"\n\nStay to keep editing, or discard the unsaved changes and continue."},context.temp_allocator)
    buttons:=[2]sdl.MessageBoxButtonData{
        {flags={.RETURNKEY_DEFAULT,.ESCAPEKEY_DEFAULT},buttonID=0,text="Stay"},
        {buttonID=1,text="Discard changes"},
    }
    choice:i32
    return sdl.ShowMessageBox({flags={.WARNING},window=state.window,title="Unsaved changes",
        message=strings.clone_to_cstring(message,context.temp_allocator),numbuttons=2,buttons=raw_data(&buttons)},&choice) && choice==1
}
focused :: proc() -> bool { return state.focused }
input_cancelled :: proc()->bool { return state.cancelled }
seconds :: proc() -> f64 { return f64(sdl.GetTicksNS())/1e9 }
set_cursor :: proc(kind:MouseCursor) {
    cursor:=sdl.GetDefaultCursor()
    if kind!=.DEFAULT {
        if state.cursor[kind]==nil {
            shapes:=[MouseCursor]sdl.SystemCursor{.DEFAULT=.DEFAULT,.RESIZE_EW=.EW_RESIZE,.RESIZE_NS=.NS_RESIZE,.POINTER=.POINTER,.TEXT=.TEXT}
            state.cursor[kind]=sdl.CreateSystemCursor(shapes[kind])
        }
        if state.cursor[kind]!=nil { cursor=state.cursor[kind] }
    }
    _=sdl.SetCursor(cursor)
}
clipboard_set :: proc(_:rawptr,text:string)->bool { return sdl.SetClipboardText(strings.clone_to_cstring(text,context.temp_allocator)) }
clipboard_get :: proc(_:rawptr)->(string,bool) {
    data:=sdl.GetClipboardText()
    if data==nil { return "",false }
    defer sdl.free(data)
    return strings.clone(string(cstring(data)),context.temp_allocator),true
}
mouse_position :: proc()->Vector2 { return state.mouse }
// Rebase absolute input at the warp destination without adding the jump to
// motion. SDL's subsequent motion event at that position then has zero travel.
wrap_mouse_in_rect :: proc(bounds:Rectangle) -> Vector2 {
    point:=state.mouse
    if bounds.width<4 || bounds.height<4 || contains(point,bounds) { return point }
    origin:=Vector2{bounds.x,bounds.y}
    size:=Vector2{bounds.width,bounds.height}
    for axis in 0..<2 {
        offset:=point[axis]-origin[axis]
        if offset>=0 && offset<size[axis] { continue }
        wrapped:=offset-math.floor(offset/size[axis])*size[axis]
        // Land far enough inside the edge to survive native pixel rounding.
        point[axis]=origin[axis]+clamp(wrapped,f32(1),size[axis]-2)
    }
    native:=point/state.window_units
    sdl.WarpMouseInWindow(state.window,native.x,native.y)
    state.mouse=point
    return point
}

mouse_delta :: proc()->Vector2 { return state.delta }
mouse_wheel :: proc()->f32 { return state.wheel.y }
mouse_wheel_delta :: proc()->Vector2 { return state.wheel }
mouse_down :: proc(b:MouseButton)->bool { return b in state.buttons }
mouse_pressed :: proc(b:MouseButton)->bool { return b in state.presses }
mouse_released :: proc(b:MouseButton)->bool { return b in state.releases }
mouse_press_modifiers :: proc(b:MouseButton)->Key_Modifiers { return state.mouse_modifiers[b] }
mouse_click_count :: proc(b:MouseButton)->u8 { return state.press_clicks[b] }
press_position :: proc(b:MouseButton)->Vector2 { return state.pressed_at[b] }
release_position :: proc(b:MouseButton)->Vector2 { return state.released_at[b] }
key_down :: proc(k:KeyboardKey)->bool { return state.keys[int(k)] }
key_pressed :: proc(k:KeyboardKey)->bool { return state.key_presses[int(k)] }
key_press_modifiers :: proc(k:KeyboardKey)->Key_Modifiers { return state.press_modifiers[int(k)] }
key_released :: proc(k:KeyboardKey)->bool { return state.key_releases[int(k)] }
typed_text :: proc()->string { return strings.to_string(state.typed) }

pointer_event :: proc(p:Vector2) { state.delta+=p-state.mouse; state.mouse=p }
button_event :: proc(b:MouseButton,down:bool,clicks:u8=1) {
    if down {
        state.buttons+={b}; state.presses+={b}; state.pressed_at[b]=state.mouse; state.press_clicks[b]=clicks
        state.mouse_modifiers[b]=current_key_modifiers()
    }
    else { state.buttons-={b}; state.releases+={b}; state.released_at[b]=state.mouse }
}
current_key_modifiers :: proc()->Key_Modifiers {
    shortcut:=key_down(.LCTRL) || key_down(.RCTRL)
    when ODIN_OS==.Darwin { shortcut=shortcut || key_down(.LGUI) || key_down(.RGUI) }
    return {shortcut,key_down(.LSHIFT)||key_down(.RSHIFT),key_down(.LALT)||key_down(.RALT)}
}
key_event :: proc(k:KeyboardKey,down:bool) {
    i:=int(k)
    if i<=0 || i>=len(state.keys) { return }
    state.keys[i]=down
    if down {
        state.key_presses[i]=true
        state.press_modifiers[i]=current_key_modifiers()
    } else { state.key_releases[i]=true }
}
scroll_event :: proc(y:f32,x:f32=0) { state.wheel+=Vector2{x,y} }
text_event :: proc(text:string) { strings.write_string(&state.typed,text) }

poll :: proc() -> bool {
    state.delta={}; state.presses={}; state.releases={}
    state.key_presses={}; state.key_releases={}; state.wheel={}
    state.cancelled=false
    strings.builder_reset(&state.typed)
    ev:sdl.Event
    for sdl.PollEvent(&ev) { handle_event(&ev) }
    return !state.quit
}

handle_event :: proc(ev:^sdl.Event) {
    #partial switch ev.type {
    case .QUIT,.WINDOW_CLOSE_REQUESTED: state.quit=true
    case .WINDOW_RESIZED,.WINDOW_PIXEL_SIZE_CHANGED,.WINDOW_DISPLAY_SCALE_CHANGED,.WINDOW_MAXIMIZED,.WINDOW_RESTORED,.WINDOW_MINIMIZED: update_size()
    case .WINDOW_FOCUS_GAINED: state.focused=true
    case .WINDOW_FOCUS_LOST:
        state.focused=false; state.cancelled=true
        state.buttons={}; state.presses={}; state.releases={}; state.key_presses={}
        strings.builder_reset(&state.typed)
        for down,i in state.keys { if down { key_event(KeyboardKey(i),false) } }
    case .KEY_DOWN,.KEY_UP: key_event(ev.key.scancode,ev.key.down)
    case .TEXT_INPUT: text_event(string(ev.text.text))
    case .MOUSE_MOTION: pointer_event(Vector2{ev.motion.x,ev.motion.y}*state.window_units)
    case .MOUSE_BUTTON_DOWN,.MOUSE_BUTTON_UP:
        pointer_event(Vector2{ev.button.x,ev.button.y}*state.window_units)
        switch ev.button.button {
        case 1: button_event(.LEFT,ev.button.down,ev.button.clicks)
        case 2: button_event(.MIDDLE,ev.button.down,ev.button.clicks)
        case 3: button_event(.RIGHT,ev.button.down,ev.button.clicks)
        }
    case .MOUSE_WHEEL:
        direction:=f32(-1) if ev.wheel.direction==.FLIPPED else f32(1)
        scroll_event(direction*ev.wheel.y,direction*ev.wheel.x)
    }
}

begin_frame :: proc() {
    // A resize can arrive after presentation and before screenshot readback.
    // Retain the last painted target until its replacement is about to be drawn.
    if state.capture_frames && (state.target==nil || state.target.w!=state.pixels_w || state.target.h!=state.pixels_h) {
        next:=sdl.CreateTexture(state.renderer,.RGBA8888,.TARGET,state.pixels_w,state.pixels_h)
        if next!=nil {
            if state.target!=nil { sdl.DestroyTexture(state.target) }
            state.target=next
        }
    }
    if state.target!=nil { _=sdl.SetRenderTarget(state.renderer,state.target) }
    _=sdl.SetRenderClipRect(state.renderer,nil)
}
end_frame :: proc() {
    flush()
    if state.target!=nil {
        _=sdl.SetRenderTarget(state.renderer,nil)
        _=sdl.RenderTexture(state.renderer,state.target,nil,nil)
    }
    _=sdl.RenderPresent(state.renderer)
    release_diagrams()
    deadline:=state.tick+1_000_000_000/60
    now:=sdl.GetTicksNS()
    if now<deadline { sdl.DelayPrecise(deadline-now) }
    state.tick=sdl.GetTicksNS()
}
screenshot_png :: proc() -> []u8 {
    if state.target==nil { return nil }
    _=sdl.SetRenderTarget(state.renderer,state.target)
    defer _=sdl.SetRenderTarget(state.renderer,nil)
    surface:=sdl.RenderReadPixels(state.renderer,nil)
    if surface==nil { return nil }
    defer sdl.DestroySurface(surface)
    stream:=sdl.IOFromDynamicMem()
    if stream==nil { return nil }
    defer sdl.CloseIO(stream)
    if !sdl.SavePNG_IO(surface,stream,false) { return nil }
    size:=sdl.GetIOSize(stream)
    if size<=0 || sdl.SeekIO(stream,0,.SEEK_SET)!=0 { return nil }
    png:=make([]u8,size,context.temp_allocator)
    if sdl.ReadIO(stream,raw_data(png),uint(size))!=uint(size) { return nil }
    return png
}
