package main

import left "left"
import right "right"

main :: proc() {
    // Creating this callback does not call right.finish from main.
    unused := proc() { right.finish() }
    _ = unused
    dispatch(left.finish)
}

dispatch :: proc(callback: proc()) {
    detour()
    step(); step()
    callback()
}

step :: proc() {
    left.finish()
    right.finish()
}

detour :: proc() {
    if false { dispatch(right.finish) }
    when ODIN_DEBUG { if false { detour() } }
    step()
}

// The parameter named callback in dispatch shadows this procedure.
callback :: proc() {}
