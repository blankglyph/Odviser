package library

import m "core:mem"

Backing :: m.Allocator
Bytes :: []u8
PacketBuilder :: Bytes

bytes :: proc(pool: Backing) -> Bytes { return make([]u8, 8, pool) }
packet :: proc(pool: Backing) -> PacketBuilder { return make([]u8, 8, pool) }
