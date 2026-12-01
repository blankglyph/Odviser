package memory_callbacks

import "base:runtime"
import "core:c"
import "core:strings"
import "core:thread"
import sdl "vendor:sdl3"

// A provider table: procedures stored in fields and called through them.
Provider :: struct {
    ctx: rawptr,
    release: proc(ctx: rawptr),
    name: proc(ctx: rawptr) -> string,
}

Binding :: struct {
    label: string,
}

binding_release :: proc(ctx: rawptr) {
    b := (^Binding)(ctx)
    delete(b.label)
    free(b)
}

binding_name :: proc(ctx: rawptr) -> string {
    b := (^Binding)(ctx)
    return strings.clone(b.label)
}

provider_make :: proc() -> Provider {
    b := new(Binding)
    b.label = strings.clone("azure")
    return Provider{ctx = b, release = binding_release, name = binding_name}
}

// p.name returns memory released here, and p.release frees the binding.
use_provider :: proc() {
    p := provider_make()
    name := p.name(p.ctx)
    delete(name)
    p.release(p.ctx)
}

// A thread worker receives its job as data and writes into it.
Job :: struct {
    input: string,
    output: string,
}

job_worker :: proc(data: rawptr) {
    job := (^Job)(data)
    job.output = strings.clone(job.input)
}

run_job :: proc() {
    job := new(Job)
    job.input = strings.clone("input")
    worker := thread.create_and_start_with_data(job, job_worker)
    thread.join(worker)
    thread.destroy(worker)
    delete(job.input)
    delete(job.output)
    free(job)
}

// SDL specifies which argument it delivers to the callback.
Dialog :: struct {
    message: string,
}

dialog_done :: proc "c" (userdata: rawptr, files: [^]cstring, filter: c.int) {
    context = runtime.default_context()
    dialog := (^Dialog)(userdata)
    dialog.message = strings.clone("done")
}

open_dialog :: proc() -> ^Dialog {
    dialog := new(Dialog)
    sdl.ShowSaveFileDialog(dialog_done, dialog, nil, nil, 0, nil)
    return dialog
}

dialog_free :: proc(dialog: ^Dialog) {
    delete(dialog.message)
    free(dialog)
}

use_dialog :: proc() {
    dialog := open_dialog()
    dialog_free(dialog)
}
