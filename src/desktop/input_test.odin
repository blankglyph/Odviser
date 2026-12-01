package desktop

import "core:strings"
import "core:testing"
import sdl "vendor:sdl3"

@test
native_event_coordinates_and_focus_loss :: proc(t:^testing.T) {
    state.window_units={0.5,0.5}
    strings.builder_init(&state.typed)
    defer { strings.builder_destroy(&state.typed); state={} }
    event:sdl.Event
    event.type=.MOUSE_BUTTON_DOWN
    event.button.button=1; event.button.down=true
    event.button.x,event.button.y=80,48
    handle_event(&event)
    testing.expect(t,mouse_down(.LEFT) && press_position(.LEFT)==Vector2{40,24})
    event.type=.MOUSE_MOTION
    event.motion.x,event.motion.y=120,80
    handle_event(&event)
    testing.expect(t,mouse_position()==Vector2{60,40} && press_position(.LEFT)==Vector2{40,24})
    event.type=.MOUSE_WHEEL
    event.wheel.x,event.wheel.y,event.wheel.direction=2,-3,.NORMAL
    handle_event(&event)
    testing.expect_value(t,mouse_wheel_delta(),Vector2{2,-3})
    event.wheel.direction=.FLIPPED
    handle_event(&event)
    testing.expect_value(t,mouse_wheel_delta(),Vector2{})
    event.type=.KEY_DOWN; event.key.scancode=.LCTRL; event.key.down=true
    handle_event(&event)
    event.type=.TEXT_INPUT; event.text.text="猫"
    handle_event(&event)
    testing.expect(t,key_down(.LCTRL) && typed_text()=="猫")
    key_event(.W,true); key_event(.W,false); key_event(.LCTRL,false)
    testing.expect(t,key_press_modifiers(.W).ctrl && !key_down(.LCTRL),"A fast chord keeps its key-down modifiers until the UI processes it")
    key_event(.LCTRL,true)
    event.type=.WINDOW_FOCUS_LOST
    handle_event(&event)
    testing.expect(t,!key_down(.LCTRL) && !mouse_down(.LEFT) && !focused())
    left:=pixel_clip(0,0,3,4,1.5)
    right:=pixel_clip(3,0,3,4,1.5)
    testing.expect(t,left.x+left.w==right.x && right.x+right.w==9 && right.h==6)
}
