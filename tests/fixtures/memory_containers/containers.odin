#+feature dynamic-literals
package containers

import "core:strings"

equal_keys :: proc() {
    m:=make(map[string]string)
    first:=strings.clone("same")
    second:=strings.clone("same")
    overwritten:=strings.clone("old")
    surviving:=strings.clone("new")
    m[first]=overwritten
    m[second]=surviving
    k,v:=delete_key(&m,"same")
    delete(k)
    delete(v)
    delete(m)
}

distinct_keys :: proc() {
    m:map[string]string
    first:=strings.clone("one")
    second:=strings.clone("two")
    removed:=strings.clone("removed")
    surviving:=strings.clone("surviving")
    m[first]=removed
    map_insert(&m,second,surviving)
    k1,v1:=delete_key(&m,"one")
    delete(k1)
    _=v1
    missing_key,missing_value:=delete_key(&m,"one")
    delete(missing_key)
    delete(missing_value)
    for _,value in m { delete(value) }
    delete(m)
}
runtime_keys :: proc(a,b:string) {
    m:=make(map[string]string)
    first:=strings.clone(a)
    second:=strings.clone(b)
    old:=strings.clone("old")
    fresh:=strings.clone("fresh")
    m[first]=old
    m[second]=fresh
    key,val:=delete_key(&m,b)
    delete(key)
    delete(val)
    delete(m)
}
same_source :: proc(a:string) {
    m:=make(map[string]int)
    first:=strings.clone(a)
    second:=strings.clone(a)
    m[first]=1
    old,_,existed:=map_upsert(&m,second,2)
    if existed { delete(old) }
    delete(m)
}
clear_map :: proc() {
    m:map[string]string
    a:=strings.clone("k")
    b:=strings.clone("old")
    m[a]=b
    clear(&m)
    c:=strings.clone("k")
    d:=strings.clone("new")
    m[c]=d
    k,v:=delete_key(&m,c)
    delete(k); delete(v); delete(m)
}
Owned :: struct { child:^int }
array_replace :: proc() {
    a:=make([dynamic]Owned,2)
    first:=new(int)
    second:=new(int)
    replacement:=new(int)
    a[0]=Owned{child=first}
    a[1]=Owned{child=second}
    a[0]=Owned{child=replacement}
    for item in a { free(item.child) }
    delete(a)
}
clear_array :: proc() {
    a:=make([dynamic]^int,0,4)
    removed:=new(int)
    saved:=new(int)
    fresh:=new(int)
    append(&a,removed,saved)
    alias:=a[1]
    clear(&a)
    append(&a,fresh)
    free(alias); free(a[0]); delete(a)
}
resize_array :: proc() {
    a:=make([dynamic]^int,0,4)
    keep:=new(int)
    removed:=new(int)
    append(&a,keep,removed)
    resize_dynamic_array(&a,1)
    resize(&a,2)
    free(a[0]); free(a[1]); delete(a)
}
shrink_array :: proc() {
    a:=make([dynamic]^int,0,4)
    keep:=new(int)
    tail:=new(int)
    append(&a,keep,tail)
    ok,_:=shrink(&a,1)
    if !ok { free(a[1]) }
    free(a[0]); delete(a)
}
shrink_capacity :: proc() {
    a:=make([dynamic]^int,0,8)
    keep:=new(int)
    append(&a,keep)
    shrink(&a)
    free(a[0]); delete(a)
}
remove_elements :: proc() {
    a0:=new(int); a1:=new(int); a2:=new(int); a3:=new(int); a4:=new(int)
    a:=[dynamic]^int{a0,a1,a2,a3,a4}
    ordered_remove(&a,1)
    unordered_remove(&a,0)
    remove_range(&a,1,2)
    last:=pop(&a)
    free(last)
    first,ok:=pop_front_safe(&a)
    if ok { free(first) }
    delete(a)
}

branch_clear :: proc(flag:bool) {
    m:=make(map[string]^int)
    old:=new(int)
    m["item"]=old
    if flag { clear(&m) }
    _,v:=delete_key(&m,"item")
    free(v)
    delete(m)
}
backing_moves :: proc() {
    a:=make([dynamic]^int,1,4)
    payload:=new(int)
    a[0]=payload
    owned:=a[0]
    stable:=&a[0]
    resize(&a,2)
    _=stable^
    old_view:=a[:]
    resize(&a,20)
    _=old_view[0]
    live:=&a[0]
    _=live^
    free(owned)
    delete(a)
}
shrink_borrow :: proc() {
    a:=make([dynamic]int,1,4)
    old:=&a[0]
    ok,_:=shrink(&a)
    if !ok { _=old^ }
    if ok { _=old^ }
    delete(a)
}

update_slot :: proc() {
    m:=make(map[string]^int)
    old:=new(int); replaced:=new(int); last:=new(int)
    ptr:=map_insert(&m,"entry",old)
    m["entry"]=replaced
    saved:=ptr^
    ptr^=last
    free(saved)
    alias:=&m
    _,v:=delete_key(alias,"entry")
    free(v)
    delete(m)
}
copied_descriptor :: proc() {
    a:=make([dynamic]^int,1,2)
    old:=new(int); live:=new(int)
    a[0]=old
    copy:=a
    copy[0]=live
    free(a[0])
    delete(a)
}
append_spread :: proc() {
    a:=[dynamic]^int{}
    left:=new(int); right:=new(int)
    src:=[dynamic]^int{left,right}
    append(&a,..src[:])
    clear(&src)
    free(a[1]); delete(src); delete(a)
}

Table :: struct { entries:map[string]^int }
owner_replace :: proc(h:^Table) {
    h.entries=make(map[string]^int)
    old:=new(int); live:=new(int)
    h.entries["x"]=old
    h.entries["x"]=live
    _,v:=delete_key(&h.entries,"x")
    free(v); delete(h.entries)
}

shrink_zero :: proc() {
    a:=make([dynamic]^int,1,2)
    child:=new(int)
    a[0]=child
    ok,_:=shrink(&a,0)
    if !ok { free(a[0]); delete(a) }
}
map_shrink :: proc() {
    m:=make(map[string]^int)
    key:=strings.clone("keep"); item:=new(int)
    m[key]=item
    shrink(&m)
    k,v:=delete_key(&m,"keep")
    delete(k); free(v); delete(m)
}
spread_window :: proc() {
    a:=[dynamic]^int{}
    left:=new(int); right:=new(int)
    src:=[dynamic]^int{left,right}
    append(&a,..src[1:])
    free(a[0]); delete(a); delete(src)
}

produce :: proc() -> map[string]^int {
    m:=make(map[string]^int)
    first:=new(int); second:=new(int)
    m["one"]=first; m["two"]=second
    return m
}
consume :: proc() {
    m:=produce()
    _,v:=delete_key(&m,"one")
    free(v)
    _,missing:=delete_key(&m,"one")
    free(missing)
    delete(m)
}

check_presence :: proc() {
    m:=make(map[string]^int)
    old:=new(int); live:=new(int)
    m["one"]=old
    if _,ok:=m["one"]; ok { m["one"]=live }
    if _,ok:=&m["two"]; ok { free(old) }
    _,v:=delete_key(&m,"one")
    free(v); delete(m)
}
