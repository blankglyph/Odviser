package roots

import "shared"
import "core:strings"

app :: proc() {
    document:=shared.create()
    shared.consume(document)
}

benchmark :: proc() {
    sample:=shared.create()
    _=len(sample)
}

other_consumer :: proc() {
    unrelated_text:=strings.clone("other caller")
    shared.consume(unrelated_text)
}

publish :: proc(cache:^shared.Cache) {
    saved:=strings.clone("saved")
    shared.remember(cache,saved)
}

open_dispatch :: proc(callback:proc()) {
    callback()
}

local_copy :: proc() -> string { return strings.clone("same caller") }
siblings :: proc() {
    first:=local_copy()
    delete(first)
    second:=local_copy()
    _=len(second)
}

unrelated :: proc() {
    separate:=new(int)
    free(separate)
}
