#+build linux
package desktop

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import sdl "vendor:sdl3"

@(private)
folder_picker: struct {
    mutex:sync.Mutex,
    request:uintptr,
    pending:bool,
    result:Maybe(Folder_Picker_Result),
}

@(private)
Folder_Picker_Result :: struct { path,error:string }

start_folder_picker :: proc(initial:string,title:cstring) -> string {
    properties := sdl.CreateProperties()
    if properties==0 { return string(sdl.GetError()) }
    defer sdl.DestroyProperties(properties)
    directory := initial
    if initial!="" && !strings.has_suffix(initial,"/") {
        directory = strings.concatenate({initial,"/"},context.temp_allocator)
    }
    location := strings.clone_to_cstring(directory,context.temp_allocator)
    if !sdl.SetPointerProperty(properties,sdl.PROP_FILE_DIALOG_WINDOW_POINTER,state.window) ||
       !sdl.SetStringProperty(properties,sdl.PROP_FILE_DIALOG_LOCATION_STRING,location) ||
       !sdl.SetStringProperty(properties,sdl.PROP_FILE_DIALOG_TITLE_STRING,title) {
        return strings.clone(string(sdl.GetError()),context.temp_allocator)
    }

    request:uintptr
    {
        sync.mutex_lock(&folder_picker.mutex)
        defer sync.mutex_unlock(&folder_picker.mutex)
        if folder_picker.pending { return "" }
        folder_picker.pending = true
        folder_picker.request += 1
        request = folder_picker.request
    }
    // SDL may deliver the result inline or on a worker thread.
    sdl.ShowFileDialogWithProperties(.OPENFOLDER,complete_folder_picker,rawptr(request),properties)
    return ""
}

@(private)
complete_folder_picker :: proc "c" (request:rawptr,files:[^]cstring,_:c.int) {
    context = runtime.default_context()
    sync.mutex_lock(&folder_picker.mutex)
    defer sync.mutex_unlock(&folder_picker.mutex)
    if !folder_picker.pending || folder_picker.request!=uintptr(request) || folder_picker.result!=nil { return }

    result:Folder_Picker_Result
    if files==nil {
        message := string(sdl.GetError())
        if message=="" { message="The desktop file chooser returned an error." }
        result.error = strings.clone(message)
    } else if files[0]!=nil {
        result.path = strings.clone(string(files[0]))
    }
    folder_picker.result = result
}

// Clone into frame memory before releasing the callback's copy.
take_folder_picker_result :: proc() -> (path,error:string,ready:bool) {
    sync.mutex_lock(&folder_picker.mutex)
    defer sync.mutex_unlock(&folder_picker.mutex)
    result,ok := folder_picker.result.?
    if !ok { return "","",false }
    path = strings.clone(result.path,context.temp_allocator)
    error = strings.clone(result.error,context.temp_allocator)
    clear_folder_picker_locked()
    return path,error,true
}

@(private)
close_folder_picker :: proc() {
    sync.mutex_lock(&folder_picker.mutex)
    defer sync.mutex_unlock(&folder_picker.mutex)
    clear_folder_picker_locked()
}

@(private)
clear_folder_picker_locked :: proc() {
    if result,ok := folder_picker.result.?; ok {
        allocator := runtime.default_context().allocator
        delete(result.path,allocator)
        delete(result.error,allocator)
    }
    folder_picker.result = nil
    folder_picker.pending = false
}
