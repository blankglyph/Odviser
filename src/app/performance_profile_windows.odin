package main

import win "core:sys/windows"

profile_peak_working_set :: proc() -> Maybe(u64) {
    counters:=win.PROCESS_MEMORY_COUNTERS{cb=size_of(win.PROCESS_MEMORY_COUNTERS)}
    if win.GetProcessMemoryInfo(win.GetCurrentProcess(),&counters,counters.cb) {
        return u64(counters.PeakWorkingSetSize)
    }
    return nil
}
