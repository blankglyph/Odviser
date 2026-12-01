package memory_fields

import "core:strings"
import "records"

Entry :: struct { text: string }

same_type_args :: proc(one, two: ^Entry) {
    one.text = strings.clone("first receiver")
    two.text = strings.clone("second receiver")
    delete(one.text)
}

distinct_receivers :: proc() {
    x, y: Entry
    same_type_args(&x, &y)
}

reassigned_field :: proc() {
    s: Entry
    s.text = strings.clone("overwritten")
    s.text = strings.clone("replacement")
    delete(s.text)
}

copy_plain :: proc() {
    before: Entry
    after := before
    before.text = strings.clone("original only")
    after.text = strings.clone("copy only")
    delete(after.text)
}

return_copy :: proc(src: ^Entry) -> Entry {
    out := src^
    out.text = strings.clone("returned copy")
    return out
}

destroy_copy :: proc() {
    src: Entry
    src.text = strings.clone("left in source")
    result := return_copy(&src)
    delete(result.text)
}

snapshot :: proc() {
    original := Entry{text = strings.clone("shared before copy")}
    copied := original
    original.text = strings.clone("later source write")
    delete(copied.text)
}

destroy :: proc(e: ^Entry) { delete(e.text) }
overwrite_then_destroy :: proc() {
    record: Entry
    alias := &record
    alias.text = strings.clone("lost before destroy")
    record.text = strings.clone("seen by destroy")
    destroy(alias)
}

branch :: proc(flag: bool) {
    value: Entry
    value.text = strings.clone("original branch")
    if flag { value.text = strings.clone("conditional branch") }
    delete(value.text)
}

copy_then_free_twice :: proc() {
    first := Entry{text = strings.clone("shallow copy")}
    second := first
    delete(first.text)
    delete(second.text)
}

Pointed :: struct { value: ^int }
copy_pointer_field :: proc() {
    first := Pointed{value = new_clone(1)}
    second := first
    first.value = new_clone(2)
    free(second.value)
}

Nested :: struct { member: Entry }
embedded_copy :: proc() {
    outer: Nested
    outer.member.text = strings.clone("original embedded field")
    second := outer
    second.member.text = strings.clone("copy embedded field")
    delete(outer.member.text)
}

existing_address :: proc() {
    value: Entry
    address := &value
    value.text = strings.clone("lost on record assignment")
    value = Entry{text = strings.clone("read through existing address")}
    delete(address.text)
}

returned_outside_project :: proc(src: ^Entry) -> Entry {
    copy := src^
    copy.text = strings.clone("given to caller")
    return copy
}

reset_fields :: proc(one,two: ^Entry) {
    one.text = strings.clone("left temp",context.temp_allocator)
    two.text = strings.clone("right temp",context.temp_allocator)
    free_all(context.temp_allocator)
}

distinct_reset :: proc() {
    x,y: Entry
    reset_fields(&x,&y)
}

copy_document :: proc(src: ^records.Document) -> records.Document {
    result := src^
    result.lines = make([dynamic]records.Line)
    for &source in src.lines {
        line := source
        line.text = strings.clone("appended value")
        append(&result.lines,line)
        line.text = strings.clone("changed after append")
    }
    return result
}

free_copy_document :: proc(src: ^records.Document) {
    copy := copy_document(src)
    for line in copy.lines { delete(line.text) }
    delete(copy.lines)
}
