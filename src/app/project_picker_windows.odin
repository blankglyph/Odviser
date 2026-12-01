#+build windows
package main

import "core:fmt"
import "core:sys/windows"
import gfx "../desktop"

// Use the Common Item Dialog in folder mode, with the editor as modal owner.
// An empty path with no error means the user canceled.
pick_project_folder :: proc(initial:string) -> (path,err:string) {
    hr:=windows.CoInitializeEx(nil,.APARTMENTTHREADED)
    if windows.FAILED(hr) { return "",fmt.aprintf("Cannot initialize folder picker (0x%08x)",u32(hr)) }
    defer windows.CoUninitialize()
    dialog:^windows.IFileDialog
    hr=windows.CoCreateInstance(windows.CLSID_FileOpenDialog,nil,windows.CLSCTX_INPROC_SERVER,windows.IID_IFileDialog,cast(^rawptr)&dialog)
    if windows.FAILED(hr) { return "",fmt.aprintf("Cannot create folder picker (0x%08x)",u32(hr)) }
    defer dialog.Release(dialog)
    options:windows.FILEOPENDIALOGOPTIONS
    hr=dialog.GetOptions(dialog,&options)
    if windows.SUCCEEDED(hr) { hr=dialog.SetOptions(dialog,options | windows.FOS_PICKFOLDERS | windows.FOS_FORCEFILESYSTEM | windows.FOS_PATHMUSTEXIST | windows.FOS_NOCHANGEDIR) }
    if windows.FAILED(hr) { return "",fmt.aprintf("Cannot configure folder picker (0x%08x)",u32(hr)) }
    _=dialog.SetTitle(dialog,windows.utf8_to_wstring("Open an existing Odin project"))
    _=dialog.SetOkButtonLabel(dialog,windows.utf8_to_wstring("Open project"))
    folder:^windows.IShellItem
    if windows.SUCCEEDED(windows.SHCreateItemFromParsingName(windows.utf8_to_wstring(initial),nil,windows.IID_IShellItem,cast(^rawptr)&folder)) {
        _=dialog.SetFolder(dialog,folder); folder.Release(folder)
    }
    hr=dialog.Show(dialog,cast(windows.HWND)gfx.window_handle())
    if hr==windows.HRESULT_FROM_WIN32(1223) { return "","" } // ERROR_CANCELLED
    if windows.FAILED(hr) { return "",fmt.aprintf("Cannot show folder picker (0x%08x)",u32(hr)) }
    item:^windows.IShellItem
    hr=dialog.GetResult(dialog,&item)
    if windows.FAILED(hr) { return "",fmt.aprintf("Cannot read selected folder (0x%08x)",u32(hr)) }
    defer item.Release(item)
    wide_path:windows.LPWSTR
    hr=item.GetDisplayName(item,.FILESYSPATH,&wide_path)
    if windows.FAILED(hr) { return "",fmt.aprintf("Cannot read folder path (0x%08x)",u32(hr)) }
    defer windows.CoTaskMemFree(wide_path)
    selected_path,conversion_error:=windows.wstring_to_utf8(windows.wstring(wide_path),-1,context.temp_allocator)
    if conversion_error!=nil || selected_path=="" { return "","Cannot decode selected folder path." }
    return selected_path,""
}
