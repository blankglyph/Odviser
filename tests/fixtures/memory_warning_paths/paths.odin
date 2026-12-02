package warning_paths

// One cleanup procedure reads a field twice on one line before it frees the
// record. Two callers can each run it on the same record, so the second run
// reads storage the first run released. The overview should present this as
// one finding at that statement with a choice of paths, not as many
// identical rows.

Pair :: struct { first, second: string }
Record :: struct { pair: Pair, label: string }
Holder :: struct { record: ^Record }

dispose :: proc(record: ^Record) {
    if record == nil { return }
    delete(record.pair.first); delete(record.pair.second)
    delete(record.label); free(record)
}

update :: proc(h: ^Holder) { dispose(h.record) }
shutdown :: proc(h: ^Holder) { dispose(h.record) }

run :: proc(h: ^Holder, frames: int) {
    for _ in 0..<frames { update(h) }
    shutdown(h)
}

main :: proc() {
    h := Holder{record=new(Record)}
    run(&h, 3)
}
