package lifetime

import "base:runtime"
import "core:thread"
import "core:mem/virtual"
import sdl "vendor:sdl3"

// Static analysis input. The overlapping lifetimes must never be executed.
read_item :: proc(arg:rawptr) {
    item:=(^int)(arg)
    _=item^
}
before_join :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    free(p)
    thread.join(t)
    thread.destroy(t)
}
after_join :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    alias:=t
    thread.join(alias)
    free(p)
    thread.destroy(t)
}
callback :: proc "c"(data:rawptr,files:[^]cstring,filter:i32) {
    context=runtime.default_context()
    read_item(data)
}
outlives_scope :: proc() {
    cookie:int
    alias:=&cookie
    sdl.ShowSaveFileDialog(callback,alias,nil,nil,0,nil)
}
copied :: proc() {
    original:=new(int)
    copy:=new_clone(original^)
    t:=thread.create_and_start_with_data(copy,read_item)
    free(original)
    thread.join(t)
    free(copy)
    thread.destroy(t)
}
launch :: proc(p:^int)->^thread.Thread {
    return thread.create_and_start_with_data(p,read_item)
}
repeated :: proc() {
    left:=new(int); right:=new(int)
    a:=launch(left); b:=launch(right)
    thread.join(a)
    free(left); free(right)
    thread.join(b)
    thread.destroy(a); thread.destroy(b)
}
reset_while_running :: proc() {
    p:=new(int,context.temp_allocator)
    t:=thread.create_and_start_with_data(p,read_item)
    free_all(context.temp_allocator)
    thread.destroy(t)
}

after_destroy :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    thread.destroy(t)
    free(p)
}
free_first :: proc() {
    p:=new(int)
    free(p)
    t:=thread.create_and_start_with_data(p,read_item)
    thread.destroy(t)
}
conditional_join :: proc(wait:bool) {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    if wait { thread.join(t) }
    free(p)
    thread.destroy(t)
}
if_done :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    if thread.is_done(t) { free(p) }
    thread.destroy(t)
}
unchecked_done :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    _=thread.is_done(t)
    free(p)
    thread.destroy(t)
}
cancel_request :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    thread.terminate(t,1)
    free(p)
    thread.destroy(t)
}
many :: proc() {
    for i in 0..<2 {
        p:=new(int)
        t:=thread.create_and_start_with_data(p,read_item)
        if i==0 { thread.join(t) }
        free(p)
        thread.destroy(t)
    }
}
stack_joined :: proc() {
    p:int
    t:=thread.create_and_start_with_data(&p,read_item)
    defer thread.destroy(t)
}
watcher :: proc "c"(data:rawptr,event:^sdl.Event)->bool {
    context=runtime.default_context()
    read_item(data)
    return true
}
remove_watch :: proc() {
    p:=new(int)
    _=sdl.AddEventWatch(watcher,p)
    sdl.RemoveEventWatch(watcher,p)
    free(p)
}
wait_for :: proc(t:^thread.Thread) { thread.join(t) }
wait_in_helper :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    wait_for(t)
    free(p)
    thread.destroy(t)
}
stack_wrapper :: proc() {
    cookie:int
    sdl_register(&cookie)
}
sdl_register :: proc(cookie:^int) {
    sdl.ShowSaveFileDialog(callback,cookie,nil,nil,0,nil)
}
Shared :: struct { ptr:^int }
shallow :: proc() {
    p:=new(int)
    copied:=Shared{ptr=p}
    t:=thread.create_and_start_with_poly_data(copied,proc(data:Shared){ _=data.ptr^ })
    free(p)
    thread.destroy(t)
}

Work :: struct { worker:^thread.Thread, value:int }
read_work :: proc(arg:rawptr) { p:=(^Work)(arg); _=p.value }
failed_launch :: proc() {
    p:=new(Work)
    p.worker=thread.create_and_start_with_data(p,read_work)
    if p.worker==nil { free(p); return }
    thread.destroy(p.worker)
    free(p)
}

temp_worker :: proc() {
    p:=new(int,context.temp_allocator)
    _=p^
}
local_temp :: proc() {
    t:=thread.create_and_start(temp_worker)
    free_all(context.temp_allocator)
    thread.destroy(t)
}
shared_context :: proc(arena:^virtual.Arena) {
    ctx:=context
    ctx.temp_allocator=virtual.arena_allocator(arena)
    t:=thread.create_and_start(temp_worker,init_context=ctx)
    virtual.arena_free_all(arena)
    thread.destroy(t)
}
reset_helper :: proc() { free_all(context.temp_allocator) }
reset_in_helper :: proc() {
    p:=new(int,context.temp_allocator)
    t:=thread.create_and_start_with_data(p,read_item)
    reset_helper()
    thread.destroy(t)
}
join_last :: proc(n:int) {
    p:=new(int)
    last:^thread.Thread
    for i in 0..<n { last=thread.create_and_start_with_data(p,read_item) }
    if last!=nil { thread.join(last) }
    free(p)
}

failed_watch :: proc() {
    p:=new(int)
    if !sdl.AddEventWatch(watcher,p) { free(p) }
}
result_cookie :: proc()->(cookie:int) {
    sdl.ShowSaveFileDialog(callback,&cookie,nil,nil,0,nil)
    return
}
Plain :: struct { value:int }
copied_record :: proc() {
    source:=new(Plain)
    t:=thread.create_and_start_with_poly_data(source^,proc(data:Plain){ _=data.value })
    free(source)
    thread.destroy(t)
}
copied_scalar :: proc() {
    source:=new(int)
    t:=thread.create_and_start_with_poly_data(source^,proc(data:int){ _=data })
    free(source)
    thread.destroy(t)
}
free_item :: proc(arg:rawptr) { free(arg) }
released_twice :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,free_item)
    thread.join(t)
    free(p)
    thread.destroy(t)
}

chosen_handle :: proc(first:bool) {
    left:=new(int)
    right:=new(int)
    a:=thread.create_and_start_with_data(left,read_item)
    b:=thread.create_and_start_with_data(right,read_item)
    wait:=a
    if !first { wait=b }
    thread.join(wait)
    if first { free(left) } else { free(right) }
    thread.destroy(a)
    thread.destroy(b)
}
interior :: proc() {
    data:=make([dynamic]int,1)
    t:=thread.create_and_start_with_data(&data[0],read_item)
    delete(data)
    thread.destroy(t)
}

maybe_read :: proc(p:^int,enabled:bool) { if enabled { _=p^ } }
skipped_access :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_poly_data2(p,false,maybe_read)
    free(p)
    thread.destroy(t)
}

read_temp :: proc() { temp_worker() }
nested_context :: proc(arena:^virtual.Arena) {
    ctx:=context
    ctx.temp_allocator=virtual.arena_allocator(arena)
    t:=thread.create_and_start(read_temp,init_context=ctx)
    virtual.arena_free_all(arena)
    thread.destroy(t)
}
join_both :: proc() {
    p:=new(int)
    a:=thread.create_and_start_with_data(p,read_item)
    b:=thread.create_and_start_with_data(p,read_item)
    thread.join_multiple(a,b)
    free(p)
    thread.destroy(a)
    thread.destroy(b)
}

detached_join :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item,self_cleanup=true)
    thread.join(t)
    free(p)
}

wait_and_free :: proc(t:^thread.Thread,p:^int) { thread.join(t); free(p) }
finish_in_helper :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,read_item)
    wait_and_free(t,p)
    thread.destroy(t)
}
