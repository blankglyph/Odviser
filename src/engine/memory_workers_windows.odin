package engine

import win "core:sys/windows"

memory_host_mib :: proc()->int {
    status:=win.MEMORYSTATUSEX{dwLength=size_of(win.MEMORYSTATUSEX)}
    if win.GlobalMemoryStatusEx(&status) {
        return int(min(status.ullAvailPhys,status.ullAvailPageFile)>>20)
    }
    return 0
}
