package semantics

import wire "core:sync/chan"

Packet :: struct { data: string }
Port :: struct { outbox: wire.Chan(Packet) }

send_packet :: proc(port: ^Port, packet: Packet) {
    ok := wire.try_send(port.outbox, packet)
    if !ok { delete(packet.data) }
}

receive_packet :: proc(port: ^Port) {
    packet, ok := wire.try_recv(port.outbox)
    if ok { delete(packet.data) }
}
