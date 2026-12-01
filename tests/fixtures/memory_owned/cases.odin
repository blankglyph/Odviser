package memory_owned
import "core:strings"

Reply :: struct { text: string, mine: bool }
close :: proc(r: ^Reply) {
    if r == nil { return }
    if r.mine { delete(r.text) }
    r^ = {}
}

make_reply :: proc(value: string, owned: bool) -> Reply {
    return Reply{text=value, mine=owned}
}

owned :: proc() {
    r := make_reply(strings.clone("owned"), true)
    close(&r)
}

borrowed :: proc() {
    r := make_reply("borrowed literal", false)
    close(&r)
}

borrowed_heap :: proc() {
    s := strings.clone("borrowed heap")
    r := make_reply(s, false)
    close(&r)
    delete(s)
}

copy_flag :: proc() {
    r := Reply{text=strings.clone("copy"), mine=true}
    copy := r
    copy.mine = false
    close(&copy)
    close(&r)
}

replace :: proc() {
    r := Reply{text=strings.clone("old")}
    r.mine = true
    r.text = strings.clone("new")
    close(&r)
}

conditional :: proc(flag: bool) {
    r := make_reply(strings.clone("runtime"), flag)
    close(&r)
}

choose :: proc(flag: bool, loan: string) -> Reply {
    r: Reply
    if flag {
        r.text = strings.clone("owned arm")
        r.mine = true
        return r
    }
    r.text = loan
    return r
}
branch_result :: proc(flag: bool) {
    s := strings.clone("caller loan")
    r := choose(flag, s)
    close(&r)
    delete(s)
}

wrapper :: proc(flag: bool) {
    r := make_reply(strings.clone("wrapper"), flag)
    close(&r)
}
wrapper_callers :: proc() {
    wrapper(true)
    wrapper(false)
}
conditional_change :: proc(flag: bool) {
    r := Reply{text=strings.clone("maybe owned")}
    if flag { r.mine=true }
    close(&r)
}
no_release :: proc() {
    r := Reply{text=strings.clone("loan only")}
    when false { r.mine=true }
    close(&r)
}

Loan :: struct { value: string, on_loan: bool }
drop_loan :: proc(r: ^Loan) {
    if r.on_loan { return }
    delete(r.value)
}
inverse :: proc() {
    yes := Loan{value=strings.clone("inverse owned")}
    no := Loan{value=strings.clone("inverse borrowed"), on_loan=true}
    drop_loan(&yes)
    drop_loan(&no)
}

replace_at :: proc(p: ^string, v: string) { p^ = v }
through_address :: proc() {
    r := Reply{text=strings.clone("address old"), mine=true}
    replace_at(&r.text, strings.clone("address new"))
    close(&r)
}

change :: proc(p: ^bool, flag: bool) { p^ = flag }
through_flag :: proc() {
    r := Reply{text=strings.clone("address flag")}
    change(&r.mine, true)
    close(&r)
}
opaque :: proc(edit: proc(r: ^Reply)) {
    r := Reply{text=strings.clone("opaque flag"), mine=true}
    edit(&r)
    close(&r)
}
close_if :: proc(r: ^Reply, enabled: bool) {
    if enabled && r.mine { delete(r.text) }
}
disabled :: proc() {
    r := Reply{text=strings.clone("disabled"), mine=true}
    close_if(&r, false)
}

Pointer_Record :: struct { item:^int, managed:bool }
dispose_pointer :: proc(r:^Pointer_Record) {
    if r.managed { free(r.item) }
}
owned_read :: proc() {
    p:=new(int)
    r:=Pointer_Record{item=p,managed=true}
    dispose_pointer(&r)
    _=p^
}
borrowed_read :: proc() {
    p:=new(int)
    r:=Pointer_Record{item=p}
    dispose_pointer(&r)
    _=p^
    free(p)
}
Separate :: struct { value:string, selected:bool }
unrelated_test :: proc(s:^Separate) {
    if s.selected { s.selected=false }
    delete(s.value)
}

optional_close :: proc(flag:bool) {
    r := Reply{text=strings.clone("optional call"), mine=true}
    if flag { close(&r) }
}
conditional_replacement :: proc(flag:bool) {
    r := Reply{text=strings.clone("old on false"), mine=true}
    if flag { r.text=strings.clone("new on true") }
    close(&r)
}

selected_return :: proc(flag:bool, value:string) -> Reply {
    r := make_reply(value,flag)
    if flag { return (r) }
    return r
}
