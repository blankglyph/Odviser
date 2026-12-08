package main

import "core:testing"
import e "../engine"

@test
memory_partial_rows_open_limits :: proc(t:^testing.T) {
    v:Cleanup_Review_View
    testing.expect(t,!memory_has_limits(&v))
    append(&v.overview.borrows,e.Memory_Borrow{limited=true})
    defer delete(v.overview.borrows)
    e.memory_count_partial_rows(&v.index,&v.overview)
    testing.expect(t,memory_has_limits(&v))
    clear(&v.overview.borrows)
    append(&v.index.ownership,e.Memory_Ownership{limited=true})
    defer delete(v.index.ownership)
    e.memory_count_partial_rows(&v.index,&v.overview)
    testing.expect(t,memory_has_limits(&v))
}
