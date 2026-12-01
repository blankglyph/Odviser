package control_flow

import "core:fmt"

load_express :: proc() { fmt.println("Load the express van") }
load_standard :: proc() { fmt.println("Load the standard van") }
dispatch :: proc() { fmt.println("Dispatch the van") }

if_else :: proc(express: bool) {
    if express {
        load_express()
    } else {
        load_standard()
    }
    dispatch()
}

else_if :: proc(weight: int) -> string {
    size: string
    if weight <= 1 {
        size = "small"
    } else if weight <= 5 {
        size = "medium"
    } else {
        size = "large"
    }
    return size
}

early_return :: proc(ready: bool) {
    if !ready {
        return
    }
    dispatch()
}
