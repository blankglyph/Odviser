package engine

import "core:slice"

// Query fingerprints select candidates. Replay requires an exact match
// of the ordered inputs and every frontier read, including empty rows.
// Verification does not allocate a second copy of the stored witness.
Memory_Witness :: struct {
    words:[dynamic]int,
    prior:[]int,
    at,limit:int,
    checking:bool,
}

memory_witness :: proc(w:^Memory_Witness,words:..int)->bool {
    if w.checking {
        if len(words)>len(w.prior)-w.at || !slice.equal(w.prior[w.at:w.at+len(words)],words) { return false }
        w.at+=len(words)
    } else {
        if len(words)>w.limit-len(w.words) { return false }
        append(&w.words,..words)
    }
    return true
}
