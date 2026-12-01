package control_flow

import "core:fmt"

switch_zone :: proc(zone: int) -> string {
    lane: string
    switch zone {
    case 1, 2:
        lane = "local"
    case 3:
        lane = "regional"
    case:
        lane = "manual"
    }
    return lane
}

Shipping_Label :: union {int, string}

type_switch_label :: proc(label: Shipping_Label) {
    switch item in label {
    case int:
        fmt.println("Tracking number", item)
    case string:
        fmt.println("Recipient", item)
    case:
        fmt.println("Send label for review")
    }
}
