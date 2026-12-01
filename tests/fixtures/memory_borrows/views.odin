package views

import "core:mem"
import "core:strings"
import "core:mem/virtual"

// Static analysis input. No fixture procedure is executed.
slice_chain :: proc() {
    owner:=make([]u8,8)
    view:=owner[1:]
    part:=view[1:3]
    raw:=raw_data(part)
    ptr:=mem.ptr_offset(&raw[0],1)
    _=ptr^
    snapshot:=ptr^
    delete(owner)
    ptr^=3
    _=snapshot
}
strings_view :: proc() {
    owner:=strings.clone("example")
    view:=owner[1:]
    bytes:=transmute([]u8)view
    raw:=raw_data(bytes)
    copy:=strings.clone(view)
    delete(owner)
    _=raw[0]
    _=copy[0]
    delete(copy)
}
reset_view :: proc() {
    a:mem.Arena
    storage:[2048]u8
    mem.arena_init(&a,storage[:])
    allocator:=mem.arena_allocator(&a)
    owner:=make([]int,3,allocator)
    view:=owner[1:]
    unrelated:=make([]int,2)
    safe:=unrelated[:]
    free_all(allocator)
    _=view[0]
    _=safe[0]
    delete(unrelated)
}
growth :: proc() {
    a:=make([dynamic]int,1,2)
    before:=&a[0]
    append(&a,1)
    _=before^
    append(&a,2)
    _=before^
    after:=&a[0]
    _=after^
    delete(a)
}
local_escape :: proc() {
    outside:^int
    copy:int
    {
        local:=23
        outside=&local
        copy=local
        _=outside^
    }
    _=outside^
    _=copy
}
alias_write :: proc() {
    old:=new(int)
    live:=new(int)
    p:=old
    slot:=&p
    alias:=slot
    alias^=live
    free(old)
    p^=12
    free(p)
}
Pair :: struct { x,y:int }
soa_views :: proc() {
    owner:=make(#soa[]Pair,3)
    xs:=owner.x[:]
    copy:=owner[0]
    delete(owner)
    _=xs[0]
    _=copy.x
}
zipped :: proc() {
    xs:=make([]int,3)
    ys:=make([]int,3)
    view:=soa_zip(x=xs,y=ys)
    x,y:=soa_unzip(view)
    delete(xs)
    _=y[0]
    _=x[0]
    delete(ys)
}
opaque :: proc(address:uintptr) {
    ptr:=cast(^int)address
    _=ptr^
}

window :: proc(data:[]int)->[]int { return data[1:] }
returned_view :: proc() {
    first:=make([]int,3)
    second:=make([]int,3)
    a:=window(first)
    b:=window(second)
    delete(first)
    _=b[0]
    _=a[0]
    delete(second)
}
local_address :: proc()->^int { x:=5; p:=&x; return p }
returned_local :: proc() {
    p:=local_address()
    _=p^
}
arithmetic :: proc() {
    owner:=make([]u8,5)
    address:=uintptr(raw_data(owner))
    ptr:=cast(^u8)(address+1)
    delete(owner)
    _=ptr^
}
mixed :: proc(flag:bool) {
    a:=make([]int,3)
    b:=make([]int,3)
    view:=a[:] if flag else b[:]
    delete(a)
    _=view[0]
    delete(b)
}

read_byte :: proc(p:^u8) { _=p^ }
calling_reader :: proc() {
    left:=make([]u8,3); right:=make([]u8,3)
    bad:=&left[1]; good:=&right[1]
    delete(left)
    read_byte(good)
    read_byte(bad)
    delete(right)
}
heap_cell :: proc() {
    box:=new(^int)
    first:=new(int); last:=new(int)
    box^=first
    alias:=box
    alias^=last
    free(first); free(box^); free(box)
}
Item :: struct { p:^int }
field_cell :: proc() {
    holder:Item
    old:=new(int); live:=new(int)
    holder.p=old
    dest:=&holder.p
    dest^=live
    free(old); free(holder.p)
}
element_cell :: proc() {
    a:=make([dynamic]^int,1,2)
    old:=new(int); live:=new(int)
    a[0]=old
    dest:=&a[0]
    dest^=live
    free(old); free(a[0]); delete(a)
}
stack_array :: proc() {
    outside:[]int
    {
        a:[3]int
        outside=a[:]
    }
    _=outside[0]
}
int_copy :: proc() {
    a:=new(int)
    p:=a
    snapshot:=p^
    free(a)
    _=p^
    _=snapshot
}

uncertain_offset :: proc(i:int) {
    owner:=make([]u8,8)
    ptr:=mem.ptr_offset(&owner[0],i)
    delete(owner)
    _=ptr^
}
static_view :: proc() {
    view:="permanent"[1:]
    _=view[0]
}
soa_growth :: proc() {
    points:=make(#soa[dynamic]Pair,1,2)
    xs:=points.x[:]
    append(&points,Pair{})
    _=xs[0]
    append(&points,Pair{})
    _=xs[0]
    delete(points)
}

column_access :: proc() {
    xs:=make([]int,3); ys:=make([]int,3)
    view:=soa_zip(x=xs,y=ys)
    element:=&view[0]
    field:=&view[1].y
    copy:=view[0]
    delete(xs)
    _=view[0].y
    view[0].x=7
    _=element.y
    _=element.x
    _=field^
    _=copy.x
    delete(ys)
}
map_address :: proc() {
    m:=make(map[string]int)
    slot:=map_insert(&m,"key",1)
    m["key"]=2
    _=slot^
    alias:=&m["key"]
    delete(m)
    _=alias^
    _=slot^
}
conditional_reader :: proc(p:^int,enabled:bool) { if enabled { _=p^ } }
call_guard :: proc() {
    a:=make([]int,2); p:=&a[0]
    delete(a)
    conditional_reader(p,false)
    conditional_reader(p,true)
}

slot_shuffle :: proc() {
    m:=make(map[string]int,32)
    slot:=map_insert(&m,"one",1)
    m["one"]=3
    _=slot^
    m["two"]=2
    _=slot^
    delete(m)
}
region_views :: proc(arena:^virtual.Arena) {
    allocator:=virtual.arena_allocator(arena)
    outside:=make([]u8,3,allocator); keep:=outside[:]
    mark:=virtual.arena_temp_begin(arena)
    inside:=make([]u8,3,allocator); scratch:=inside[:]
    virtual.arena_temp_end(mark)
    _=keep[0]
    _=scratch[0]
}
alias_choice :: proc(flag:bool) {
    left:=make([]u8,2); right:=make([]u8,2); live:=make([]u8,2)
    p:=&left[0]; q:=&right[0]
    slot:=&p if flag else &q
    slot^=&live[0]
    delete(left); delete(right)
    _=p^; _=q^
    delete(live)
}

both_views :: proc(a,b:[]u8)->([]u8,[]u8) { return a[:],b[:] }
multiple_results :: proc() {
    a:=make([]u8,4); b:=make([]u8,4)
    first,second:=both_views(a,b)
    delete(b)
    _=first[0]; _=second[0]
    delete(a)
}
fresh_view :: proc()->[]int { owner:=make([]int,3); return owner[:] }
fresh_callers :: proc() {
    a:=fresh_view(); b:=fresh_view()
    delete(a)
    _=a[0]; _=b[0]
    delete(b)
}

result_deletion :: proc() {
    a:=make([]u8,4); b:=make([]u8,4)
    first,second:=both_views(a,b)
    delete(first)
    _=first[0]; _=second[0]
    delete(second)
}
allocated_window :: proc(allocator:mem.Allocator)->[]u8 {
    data:=make([]u8,8,allocator)
    return data[:]
}
reset_result :: proc(arena:^virtual.Arena) {
    scratch:=allocated_window(virtual.arena_allocator(arena))
    heap:=allocated_window(context.allocator)
    virtual.arena_free_all(arena)
    _=scratch[0]; _=heap[0]
    delete(heap)
}

offset_write :: proc() {
    items:=make([dynamic]^int,2,2)
    kept:=new(int); old:=new(int); fresh:=new(int)
    items[0]=kept; items[1]=old
    raw:=raw_data(items)
    destination:=mem.ptr_offset(&raw[0],1)
    destination^=fresh
    free(old); free(items[0]); free(items[1]); delete(items)
}
subslice_write :: proc() {
    items:=make([dynamic]^int,2,2)
    kept:=new(int); old:=new(int); fresh:=new(int)
    items[0]=kept; items[1]=old
    tail:=items[1:]
    tail[0]=fresh
    free(old); free(items[0]); free(items[1]); delete(items)
}

choose_view :: proc(a,b:[]u8,first:bool)->[]u8 { return a[:] if first else b[:] }
chosen_views :: proc() {
    a:=make([]u8,2); b:=make([]u8,2)
    bad:=choose_view(a,b,true); good:=choose_view(a,b,false)
    delete(a)
    _=good[0]; _=bad[0]
    delete(b)
}
