package engine

import "core:mem"

// The visited (frame, fact) states of one cleanup_flow search. Large searches
// visit millions of states, so pack each pair into one word and probe a flat
// table instead of hashing two-word map keys. Facts are never below
// CLEANUP_LAYERS when inserted, so the zero word marks a free slot. A pair
// that does not fit in 32 bits per half uses the fallback map.
Cleanup_State_Set :: struct {
    slots:[]u64, count:int,
    wide:map[[2]int]bool,
    allocator:mem.Allocator,
}

cleanup_state_set_init :: proc(s:^Cleanup_State_Set,allocator:mem.Allocator) {
    s^={allocator=allocator}
}

cleanup_state_set_destroy :: proc(s:^Cleanup_State_Set) {
    delete(s.slots,s.allocator)
    delete(s.wide)
    s^={}
}

// Insert the state; false when it was already present.
cleanup_state_insert :: proc(s:^Cleanup_State_Set,entry,fact:int) -> bool {
    if entry<int(min(i32)) || entry>int(max(i32)) || fact<=0 || fact>int(max(u32)) {
        if s.wide==nil { s.wide=make(map[[2]int]bool,s.allocator) }
        key:=[2]int{entry,fact}
        if s.wide[key] { return false }
        s.wide[key]=true
        return true
    }
    key:=u64(u32(i32(entry)))<<32 | u64(u32(fact))
    if (s.count+1)*4>len(s.slots)*3 { cleanup_state_grow(s) }
    mask:=u64(len(s.slots)-1)
    for i:=cleanup_state_hash(key)&mask;;i=(i+1)&mask {
        slot:=s.slots[i]
        if slot==key { return false }
        if slot==0 { s.slots[i]=key; s.count+=1; return true }
    }
}

@(private="file")
cleanup_state_hash :: #force_inline proc(key:u64) -> u64 {
    x:=key
    x~=x>>33; x*=0xff51afd7ed558ccd; x~=x>>33
    return x
}

@(private="file")
cleanup_state_grow :: proc(s:^Cleanup_State_Set) {
    old:=s.slots
    s.slots=make([]u64,max(1024,2*len(old)),s.allocator)
    mask:=u64(len(s.slots)-1)
    for key in old {
        if key==0 { continue }
        i:=cleanup_state_hash(key)&mask
        for s.slots[i]!=0 { i=(i+1)&mask }
        s.slots[i]=key
    }
    delete(old,s.allocator)
}
