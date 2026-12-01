package control_flow

import "core:fmt"

main :: proc() {
    if_else(true)
    if_else(false)

    for weight in ([]int{1, 5, 6}) {
        fmt.println("Parcel size", weight, else_if(weight))
    }
    early_return(false)
    early_return(true)

    for zone in ([]int{1, 2, 3, 9}) {
        fmt.println("Zone", zone, switch_zone(zone))
    }
    type_switch_label(42)
    type_switch_label("Ada")
    type_switch_label(nil)

    dispatch_after_checks([]bool{false, true})
    fmt.println("Total weight", sum_weights([]int{3, 0, 4, -1, 9}))
}
