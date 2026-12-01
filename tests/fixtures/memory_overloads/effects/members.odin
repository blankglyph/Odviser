package effects

alloc_small :: proc(_: int) -> ^int { return new(int) }
alloc_wide :: proc(_: i64) -> ^int { return new(int) }
allocate :: proc{alloc_small, alloc_wide}

discard :: proc(p: ^int, tag: i64) { free(p) }
observe :: proc(p: ^int, tag: int) { _ = p^ }
observe_alias :: observe
visit :: proc{discard, observe_alias}
