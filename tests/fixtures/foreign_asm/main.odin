package demo

foreign {
    port_in :: proc "c" (port: u16) -> u8 ---
    halt :: proc "c" () -> ! ---
    private_label :: proc "c" () ---
    buffer :: proc "c" () ---
    optional :: proc "c" () ---
    @(link_name=UNKNOWN)
    unresolved :: proc "c" () ---
}

NAME :: "api_run"

@(link_prefix="api_")
foreign {
    run :: proc "c" () ---
    @(link_name=NAME)
    other :: proc "c" () ---
}

@(link_suffix="_run")
foreign {
    api :: proc "c" () ---
}

@(export)
kernel_main :: proc "c" () {}

@(export, link_name="trap")
handle :: proc "c" () {}

ordinary :: proc() {}

main :: proc() {
    _ = port_in(42)
    halt()
}
