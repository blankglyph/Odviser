package depot

import wire "core:sync/chan"
import "core:strings"
import "core:thread"

Parcel :: struct { content: string }
Dock :: struct { ready, spare, intake, disputed: wire.Chan(Parcel) }

retire :: proc(box: ^Parcel) { delete(box.content); box^ = {} }

deliver :: proc(port: ^Dock, outgoing: Parcel) {
    accepted := wire.try_send(port.ready, outgoing)
    if !accepted {
        leftover := outgoing
        retire(&leftover)
    }
}

bake :: proc(port: ^Dock, input: ^Parcel, duplicate: bool) {
    crate: Parcel
    if duplicate {
        crate.content, _ = strings.clone(input.content)
        deliver(port, crate)
    } else {
        crate.content = input.content
        input.content = {}
        deliver(port, crate)
    }
}

unsafe_scratch :: proc(port: ^Dock) {
    buffer, _ := strings.clone("temporary", context.temp_allocator)
    item := Parcel{content=buffer}
    deliver(port, item)
}

copy_scratch :: proc(port: ^Dock) {
    temporary := context.temp_allocator
    buffer, _ := strings.clone("staging", temporary)
    item := Parcel{}
    item.content, _ = strings.clone(buffer)
    deliver(port, item)
}

take :: proc(port: ^Dock, reject: bool) -> (Parcel, bool) {
    box, ok := wire.try_recv(port.ready)
    if !ok { return {}, false }
    if reject { retire(&box); return {}, false }
    return box, true
}

Bench :: struct { kept: string }

display :: proc(seat: ^Bench, words: string) { seat.kept = words }

collect :: proc(port: ^Dock, seat: ^Bench) {
    parcel, accepted := take(port, false)
    if !accepted { return }
    words := parcel.content
    parcel.content = {}
    display(seat, words)
    retire(&parcel)
}

shift :: proc(raw: rawptr) {
    port := (^Dock)(raw)
    for {
        job, ok := wire.recv(port.intake)
        if !ok { break }
        defer retire(&job)
        bake(port, &job, false)
    }
}

launch :: proc(port: ^Dock) -> ^thread.Thread {
    return thread.create_and_start_with_data(port, shift)
}

stop :: proc(port: ^Dock) {
    _ = wire.close(port.ready)
    for {
        remainder, ok := wire.try_recv(port.ready)
        if !ok { break }
        retire(&remainder)
    }
    _ = wire.destroy(&port.ready)
}

// The other queue has the same element type and no linked receiver.
unwatched :: proc(port: ^Dock, x: Parcel) {
    _ = wire.try_send(port.spare, x)
}

ambiguous :: proc(port: ^Dock, x, unrelated: Parcel) {
    if !wire.try_send(port.disputed, x) {
        other := unrelated
        retire(&other)
        return
    }
    sender_alias := x
    retire(&sender_alias)
}

unclaimed :: proc(port: ^Dock) {
    x, ok := wire.try_recv(port.disputed)
    if !ok { retire(&x); return }
}

partial :: proc(port: ^Dock, x: Parcel, dispose: bool) {
    if !wire.try_send(port.spare, x) {
        if dispose {
            spare_copy := x
            retire(&spare_copy)
        }
    }
}

