package selectors

import "core:strings"

copy_and_release :: proc(input:string) {
    owned:=strings.clone(input)
    delete(owned)
}
