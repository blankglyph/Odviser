package shared

import "core:strings"

create :: proc() -> string {
    return strings.clone("shared")
}

consume :: proc(text:string) {
    delete(text)
}

Cache :: struct { value:string }

remember :: proc(cache:^Cache, text:string) {
    cache.value=text
}
