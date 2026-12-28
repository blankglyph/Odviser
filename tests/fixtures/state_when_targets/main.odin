package state_when_targets

Arch :: enum {amd64, arm64}
System :: enum {Linux, Windows, Darwin}

when true { ODIN_ARCH :: Arch.arm64 }
when size_of(int) == 8 { ODIN_OS :: System.Darwin }

// odviser:readonly p
architecture :: proc(p: ^int) {
    when ODIN_ARCH == .arm64 { p^ = 42 }
}

// odviser:readonly p
system :: proc(p: ^int) {
    when .Darwin != ODIN_OS { return } else { p^ = 43 }
}

// odviser:readonly p
read_only :: proc(p: ^int) {
    when ODIN_ARCH == .arm64 { _ = p^ }
}
