package strings_fixture

maybe_text :: proc() -> (value: string, ok: bool) { return "", false }
fallback_side_effect :: proc() -> string { return "late" }
consume :: proc(value: string) {}

prefilled :: proc() -> string { return "source \"quoted\" \\ path" }

source_strings :: proc() {
    empty := maybe_text() or_else ""
    escaped := maybe_text() or_else "line\n\"quoted\"\\path"
    raw := maybe_text() or_else `C:\raw\path`
    unicode := maybe_text() or_else "雪 😀"
    parenthesized := maybe_text() or_else ("parenthesized")
    lazy := maybe_text() or_else fallback_side_effect()
    direct := "direct text"
    consume(empty)
    consume(escaped)
    consume(raw)
    consume(unicode)
    consume(parenthesized)
    consume(lazy)
    consume(direct)
}
