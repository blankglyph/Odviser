package native

foreign import c "system:c"
foreign c {
    receive :: proc(value: ^int) ---
}
