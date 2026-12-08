package memory_semantics

import "base:runtime"
import "core:mem"
import "core:testing"
import f "../../tests/fixtures/memory_semantics"

// Each invocation has its own address ledger. Keep bookkeeping on the parent
// heap and observe the outstanding blocks before cleaning them up.
observe :: proc(t: ^testing.T, run: proc(), live, rejected: int, loc := #caller_location) {
    parent := runtime.heap_allocator()
    tracker: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker, parent, parent)
    defer mem.tracking_allocator_destroy(&tracker)
    tracker.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
    {
        context.allocator = mem.tracking_allocator(&tracker)
        run()
    }
    testing.expectf(t, tracker.total_allocation_count > 0, "Control did not exercise the tracker", loc=loc)
    testing.expectf(t, len(tracker.allocation_map) == live && len(tracker.bad_free_array) == rejected,
        "Expected %d outstanding and %d rejected frees, got %d and %d",
        live, rejected, len(tracker.allocation_map), len(tracker.bad_free_array), loc=loc)
    for p in tracker.allocation_map { free(p, parent) }
}

@test
independent_address_ledger :: proc(t: ^testing.T) {
    for run in ([]proc(){f.direct, f.alias, f.full_view, f.assigned, f.literal,
                         f.nonzero_clean, f.map_keys, f.elements, f.view_before,
                         f.transfer, f.loan, f.callback, f.early_read, f.once_each,
                         f.keep, f.generic_keep, f.countdown, f.separate}) {
        observe(t, run, 0, 0)
    }
    for run in ([]proc(){f.lost, f.rebound, f.positive, f.nonzero, f.capacity,
                         f.discard, f.generic_drop, f.overloads}) {
        observe(t, run, 1, 0)
    }
    observe(t, proc() { f.maybe(false) }, 1, 0)
    observe(t, proc() { f.maybe(true) }, 0, 0)
    observe(t, proc() { f.complement(true); f.complement(false) }, 0, 0)
    observe(t, proc() { f.conditional(false) }, 1, 0)
    observe(t, proc() { f.conditional(true) }, 0, 0)
    observe(t, proc() { f.choose(false) }, 1, 0)
    observe(t, proc() { f.choose(true) }, 1, 0)
    observe(t, proc() { for n in 0..=8 { f.recurse(new(int), n) } }, 0, 0)

    // This tracker rejects unknown addresses BEFORE forwarding to the heap.
    // No stale memory is read. Do not run these with a passthrough allocator.
    observe(t, f.interior, 1, 1)
    observe(t, f.repeat_index, 1, 1)
    observe(t, f.same_field, 1, 1)
    observe(t, f.twice, 0, 1)
}

@test
default_heap_zero_storage :: proc(t: ^testing.T) {
    // A wrapper can log even a zero-sized request. Check the default heap itself.
    heap := runtime.heap_allocator()
    s := make([]int, 0, heap)
    a := make([dynamic]int, heap)
    p := new(struct {}, heap)
    testing.expect(t, raw_data(s) == nil && raw_data(a) == nil && cap(a) == 0 && p == nil)
    delete(s, heap)
    delete(a)
    free(p, heap)
}
