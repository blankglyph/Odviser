package wrappers

// An import-free project type can have the same name as the runtime type.
Allocator :: struct { interval:int }
configure_local :: proc(local:^Allocator, n:int) {
    local^={interval=n}
}
