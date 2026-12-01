package wrappers
import "base:runtime"
import "core:mem"

// These procedures are analyzer input. None are executed.
heap_tracker :: proc() {
    t:mem.Tracking_Allocator
    mem.tracking_allocator_init(&t,runtime.heap_allocator())
    tracked:=mem.tracking_allocator(&t)
    p:=new(int,tracked)
    free_all(tracked)
    p^=1
    free(p,tracked)
    mem.tracking_allocator_destroy(&t)
}
arena_tracker :: proc() {
    a:mem.Arena; t:mem.Tracking_Allocator
    storage:[2048]u8; mem.arena_init(&a,storage[:])
    mem.tracking_allocator_init(&t,mem.arena_allocator(&a),runtime.heap_allocator())
    tracked:=mem.tracking_allocator(&t)
    values:=make([]int,2,tracked); view:=values[:]
    delete(values,tracked)
    _=view[0]
    free_all(tracked)
    _=view[1]
    mem.tracking_allocator_destroy(&t)
}
nested :: proc() {
    outer,inner:mem.Tracking_Allocator
    heap:=runtime.heap_allocator()
    mem.tracking_allocator_init(&inner,heap)
    inner_allocator:=mem.tracking_allocator(&inner)
    mem.tracking_allocator_init(&outer,inner_allocator,heap)
    outer.bad_free_callback=mem.tracking_allocator_bad_free_callback_add_to_array
    handle:=mem.tracking_allocator(&outer)
    kept:=new(int,handle); free(kept,handle)
    wrong:=new(int,inner_allocator); free(wrong,handle)
    free(wrong,inner_allocator)
    forgotten:=new(int,handle)
    mem.tracking_allocator_clear(&inner)
    free(forgotten,inner_allocator)
    mem.tracking_allocator_destroy(&outer)
    mem.tracking_allocator_destroy(&inner)
}
cleared :: proc() {
    t:mem.Tracking_Allocator
    mem.tracking_allocator_init(&t,runtime.heap_allocator())
    tracked:=mem.tracking_allocator(&t)
    p:=new(int,tracked)
    mem.tracking_allocator_clear(&t)
    p^=3
    free(p,tracked)
    mem.tracking_allocator_destroy(&t)
}
selective :: proc(data:rawptr, mode:mem.Allocator_Mode, size,alignment:int, old:rawptr, old_size:int,
                 loc:=#caller_location)->([]byte,mem.Allocator_Error) {
    #partial switch mode {
    case .Free_All,.Resize,.Resize_Non_Zeroed: return nil,.Mode_Not_Implemented
    }
    return runtime.heap_allocator_proc(data,mode,size,alignment,old,old_size,loc)
}
custom :: proc() {
    a:=mem.Allocator{procedure=selective,data=nil}
    p:=new(int,a)
    free_all(a)
    p^=1
    free(p,a)
}
opaque :: proc(implementation:runtime.Allocator_Proc,cookie:rawptr) {
    a:=mem.Allocator{procedure=implementation,data=cookie}
    p:=new(int,a)
    free(p,a)
    p^=1
}
resize_paths :: proc() {
    t:mem.Tracking_Allocator
    mem.tracking_allocator_init(&t,runtime.heap_allocator())
    tracked:=mem.tracking_allocator(&t)
    p:=new(u8,tracked)
    alias:=p
    _,_=mem.resize(p,1,0,allocator=tracked)
    _=alias^
    mem.tracking_allocator_destroy(&t)
}

bypass :: proc() {
    t:mem.Tracking_Allocator
    heap:=runtime.heap_allocator()
    mem.tracking_allocator_init(&t,heap)
    h:=mem.tracking_allocator(&t)
    p:=new(int,h); free(p,heap)
    mem.tracking_allocator_destroy(&t)
}
separate_metadata :: proc() {
    a:mem.Arena; t:mem.Tracking_Allocator
    buf:[2048]u8; mem.arena_init(&a,buf[:])
    mem.tracking_allocator_init(&t,runtime.heap_allocator(),mem.arena_allocator(&a))
    h:=mem.tracking_allocator(&t)
    p:=new(int,h)
    mem.tracking_allocator_destroy(&t)
    p^=2
    mem.arena_free_all(&a)
}
pass_through :: proc(data:rawptr, mode:mem.Allocator_Mode, size,alignment:int, old:rawptr, old_size:int,
                     loc:=#caller_location)->([]byte,mem.Allocator_Error) {
    backend:=cast(^mem.Allocator)data
    return backend.procedure(backend.data,mode,size,alignment,old,old_size,loc)
}
custom_delegate :: proc() {
    backing:=runtime.heap_allocator()
    a:=mem.Allocator{procedure=pass_through,data=&backing}
    p:=new(int,a); free(p,a)
}
fallback_resize :: proc() {
    a:=mem.Allocator{procedure=selective,data=nil}
    p:=new(int,a); alias:=p
    _,err:=mem.resize(p,size_of(int),80,allocator=a)
    if err!=nil { _=alias^; return }
    alias^=1
}
nested_arena :: proc() {
    a:mem.Arena; outer,inner:mem.Tracking_Allocator
    buf:[2048]u8; mem.arena_init(&a,buf[:])
    backing:=mem.arena_allocator(&a)
    mem.tracking_allocator_init(&inner,backing)
    mem.tracking_allocator_init(&outer,mem.tracking_allocator(&inner))
    tracked:=mem.tracking_allocator(&outer)
    values:=make([]int,2,tracked); view:=values[:]
    free_all(backing)
    _=view[0]
}

retain_records :: proc(keep:bool) {
    storage:[2048]u8; a:mem.Arena; t:mem.Tracking_Allocator
    mem.arena_init(&a,storage[:])
    mem.tracking_allocator_init(&t,mem.arena_allocator(&a))
    h:=mem.tracking_allocator(&t)
    t.clear_on_free_all=!keep
    p:=new(int,h); free_all(h)
    free(p,h)
}
forget_records :: proc() {
    storage:[2048]u8; a:mem.Arena; t:mem.Tracking_Allocator
    mem.arena_init(&a,storage[:])
    mem.tracking_allocator_init(&t,mem.arena_allocator(&a))
    h:=mem.tracking_allocator(&t)
    p:=new(int,h); free_all(h)
    free(p,h)
}
mixed_backing :: proc(flag:bool) {
    storage:[2048]u8; a:mem.Arena; t:mem.Tracking_Allocator
    mem.arena_init(&a,storage[:])
    if flag { mem.tracking_allocator_init(&t,runtime.heap_allocator()) }
    else { mem.tracking_allocator_init(&t,mem.arena_allocator(&a)) }
    h:=mem.tracking_allocator(&t)
    p:=new(int,h); free(p,h)
}

custom_no_free :: proc(data:rawptr, mode:mem.Allocator_Mode, size,alignment:int, old:rawptr, old_size:int,
                       loc:=#caller_location)->([]byte,mem.Allocator_Error) {
    #partial switch mode {
    case .Free,.Free_All: return nil,nil
    }
    return runtime.heap_allocator_proc(data,mode,size,alignment,old,old_size,loc)
}
noop :: proc() {
    h:=mem.Allocator{procedure=custom_no_free}
    p:=new(int,h); alias:=p
    free(p,h); free_all(h); _=alias^
}
ledger_tracker :: proc() {
    user,book:mem.Tracking_Allocator
    heap:=runtime.heap_allocator()
    mem.tracking_allocator_init(&book,heap)
    mem.tracking_allocator_init(&user,heap,mem.tracking_allocator(&book))
    h:=mem.tracking_allocator(&user)
    p:=new(int,h); free(p,h)
    mem.tracking_allocator_destroy(&user)
    mem.tracking_allocator_destroy(&book)
}
resize_variants :: proc() {
    t:mem.Tracking_Allocator
    mem.tracking_allocator_init(&t,runtime.heap_allocator())
    h:=mem.tracking_allocator(&t)
    p,err:=mem.resize_non_zeroed(nil,0,40,allocator=h)
    if err!=nil { return }
    alias:=cast(^u8)p
    _,_=mem.resize_non_zeroed(p,40,40,alignment=1,allocator=h)
    _=alias^
    _,_=mem.resize_non_zeroed(p,40,0,allocator=h)
    alias^=1
}

configure :: proc(t:^mem.Tracking_Allocator, backing:mem.Allocator) {
    mem.tracking_allocator_init(t,backing)
}
tracked_value :: proc(t:^mem.Tracking_Allocator)->^int {
    return new(int,mem.tracking_allocator(t))
}
caller_handles :: proc() {
    a:mem.Arena; heap_track,arena_track:mem.Tracking_Allocator
    storage:[2048]u8; mem.arena_init(&a,storage[:])
    configure(&heap_track,runtime.heap_allocator()); configure(&arena_track,mem.arena_allocator(&a))
    kept:=tracked_value(&heap_track); held:=tracked_value(&arena_track)
    free(kept,mem.tracking_allocator(&heap_track))
    free(held,mem.tracking_allocator(&arena_track))
}

resize_between_trackers :: proc() {
    original,other:mem.Tracking_Allocator
    heap:=runtime.heap_allocator()
    mem.tracking_allocator_init(&original,heap); mem.tracking_allocator_init(&other,heap)
    h1:=mem.tracking_allocator(&original); h2:=mem.tracking_allocator(&other)
    p:=new(int,h1)
    grown,err:=mem.resize(p,size_of(int),96,allocator=h2)
    if err!=nil { free(p,h1); return }
    free(grown,h2)
    mem.tracking_allocator_destroy(&original); mem.tracking_allocator_destroy(&other)
}

reject_alloc :: proc(data:rawptr, mode:mem.Allocator_Mode, size,alignment:int, old:rawptr, old_size:int,
                     loc:=#caller_location)->([]byte,mem.Allocator_Error) {
    return nil,.Mode_Not_Implemented
}
rejected_allocation :: proc() {
    t:mem.Tracking_Allocator
    mem.tracking_allocator_init(&t,mem.Allocator{procedure=reject_alloc})
    h:=mem.tracking_allocator(&t)
    _,_=mem.alloc_bytes(64,allocator=h)
    mem.tracking_allocator_destroy(&t)
}

inherited_context :: proc() {
    track:mem.Tracking_Allocator
    mem.tracking_allocator_init(&track,context.allocator)
    h:=mem.tracking_allocator(&track)
    p:=new(int,h); free(p,h)
    mem.tracking_allocator_destroy(&track)
}

explicit_free_modes :: proc() {
    t:mem.Tracking_Allocator; mem.tracking_allocator_init(&t,runtime.heap_allocator())
    h:=mem.tracking_allocator(&t)
    a,_:=mem.alloc_bytes(32,allocator=h)
    mem.free_bytes(a,h)
    b,_:=mem.alloc(32,allocator=h)
    mem.free_with_size(size=32,allocator=h,ptr=b)
    mem.tracking_allocator_destroy(&t)
}

arena_resize :: proc() {
    a:mem.Arena; t:mem.Tracking_Allocator
    storage:[2048]u8; mem.arena_init(&a,storage[:])
    mem.tracking_allocator_init(&t,mem.arena_allocator(&a))
    h:=mem.tracking_allocator(&t)
    bytes:=make([]u8,16,h); old:=bytes[:]
    _,_=mem.resize_bytes(bytes,64,allocator=h)
    _=old[0]
    free_all(h)
    _=old[1]
    mem.tracking_allocator_destroy(&t)
}
