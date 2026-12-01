package literals
import "core:mem"
import "core:slice"
import "base:runtime"
import "core:thread"
import "core:strings"
import sdl "vendor:sdl3"
Factory :: proc(value:string, a:mem.Allocator) -> string
Table :: struct { make_value: Factory }
locals :: proc() {
    make_value := proc(value:string, a:mem.Allocator) -> string { return strings.clone(value,a) or_else "" }
    kept := make_value("kept",context.allocator)
    delete(kept)
    dropped := make_value("dropped",context.temp_allocator)
    _=dropped
}
field :: proc() {
    table := Table{make_value=proc(value:string,a:mem.Allocator)->string { return strings.clone(value,a) or_else "" }}
    text:=table.make_value("table",context.allocator)
    delete(text)
}
known_callback :: proc() {
    p:=new(int)
    sdl.ShowSaveFileDialog(proc "c" (userdata:rawptr,files:[^]cstring,filter:i32) { context=runtime.default_context(); free(userdata) },p,nil,nil,0,nil)
}

provider := Table{make_value=proc(s:string,a:mem.Allocator)->string { return strings.clone(s,a) or_else "" }}
global_table :: proc() {
    text:=provider.make_value("global",context.allocator)
    delete(text)
}
replace_field :: proc() {
    table:Table
    table.make_value=proc(s:string,a:mem.Allocator)->string { return s }
    _=table.make_value("before",context.allocator)
    table.make_value=proc(s:string,a:mem.Allocator)->string { return strings.clone(s,a) or_else "" }
    text:=table.make_value("after",context.allocator)
    delete(text)
}
inactive :: proc() {
    when false {
        hidden:=proc(f:proc()=proc(){_=new(int)}) { f(); _=new(int) }
        hidden()
    }
}
foreign import external "system:kernel32.lib"
foreign external {
    register :: proc(cb:proc "c" (p:rawptr),cookie,other:rawptr) ---
    choose :: proc() -> Factory ---
}
opaque_callback :: proc() {
    cookie:=new(int); other:=new(int)
    register(proc "c" (p:rawptr) { context=runtime.default_context(); free(p) },cookie,other)
}
runtime_choice :: proc(flag:bool) {
    f:=choose()
    if flag { f=proc(s:string,a:mem.Allocator)->string { return s } }
    _=f("mixed",context.allocator)
    g:=choose()
    _=g("unknown",context.allocator)
}
worker :: proc() {
    p:=new(int)
    t:=thread.create_and_start_with_data(p,proc(arg:rawptr){free(arg)})
    thread.join(t)
    thread.destroy(t)
}

invoke :: proc(f:proc(p:^int), p:^int) { f(p) }
distinct_callers :: proc() {
    kept:=new(int)
    discarded:=new(int)
    invoke(proc(p:^int){free(p)},kept)
    invoke(proc(p:^int){_=p},discarded)
}

foreign external {
    edit :: proc(table:^Table) ---
}
editable :: proc() {
    table:=Table{make_value=proc(s:string,a:mem.Allocator)->string { return s }}
    edit(&table)
    _=table.make_value("possibly replaced",context.allocator)
}
returned_table :: proc() {
    factory:=proc()->Table {
        return Table{make_value=proc(s:string,a:mem.Allocator)->string { return strings.clone(s,a) or_else "" }}
    }
    table:=factory()
    text:=table.make_value("returned",context.allocator)
    delete(text)
}
call_factory :: proc(f:proc()->^int)->^int { return f() }
distinct_returns :: proc() {
    kept:=call_factory(proc()->^int { return new(int) })
    free(kept)
    lost:=call_factory(proc()->^int { return new(int) })
    _=lost
}

foreign external {
    @(link_name="sqlite3_rollback_hook")
    on_rollback :: proc(db:rawptr, handler:proc "c"(rawptr), arg:rawptr) -> rawptr ---
}
hooks :: proc() {
    database:=new(int)
    cookie:=new(int)
    on_rollback(arg=cookie, handler=proc "c"(p:rawptr) { context=runtime.default_context(); free(p) }, db=database)
    free(database)
    data:=new(int)
    sdl.SetEventFilter(proc "c"(p:rawptr,event:^sdl.Event)->bool { context=runtime.default_context(); free(p); return true }, data)
}
sort_items :: proc(xs:[]int) {
    slice.sort_by(xs,proc(x,y:int)->bool { text:=strings.clone("compare",context.temp_allocator) or_else ""; return x<y && text!="" })
}

factory_with_allocator :: proc(f:proc(a:mem.Allocator)->^int,a:mem.Allocator)->^int { return f(a) }
scoped_returns :: proc() {
    kept:=factory_with_allocator(proc(a:mem.Allocator)->^int { return new(int,a) },context.allocator)
    free(kept)
    temporary:=factory_with_allocator(proc(a:mem.Allocator)->^int { return new(int,a) },context.temp_allocator)
    _=temporary
}

dispatch_mixed :: proc(f:Factory) { _=f("test",context.allocator) }
caller_value :: proc(f:Factory) { dispatch_mixed(f) }
source_value :: proc() { dispatch_mixed(proc(s:string,a:mem.Allocator)->string { return s }) }

default_hook :: proc(p:^int,f:proc(x:^int)=proc(x:^int) { free(x) }) { f(p) }
choose_default :: proc() {
    released:=new(int); retained:=new(int)
    default_hook(released)
    default_hook(retained,proc(x:^int) { _=x })
}
