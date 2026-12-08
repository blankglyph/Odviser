package cases

import "bridge"

published: ^int

save :: proc(success: bool) {
    value := new(int)
    if success {
        published = value
    } else {
        free(value)
    }
}

forward :: proc() {
    payload := new(int)
    bridge.submit(payload)
}

dispatch :: proc(callback: proc(^int)) {
    input := new(int)
    callback(input)
}
