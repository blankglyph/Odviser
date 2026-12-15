package image

@(export, link_name="boot_init")
entry :: proc "c" () {}

@(link_prefix="__")
foreign {
    start: u8
    @(link_name=LIMIT)
    limit: u8
}

LIMIT :: "__end"

main :: proc() {}
