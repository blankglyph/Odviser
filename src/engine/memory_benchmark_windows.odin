package engine

import win "core:sys/windows"

bench_resident :: proc() -> int {
    m:=win.PROCESS_MEMORY_COUNTERS{cb=size_of(win.PROCESS_MEMORY_COUNTERS)}
    if win.GetProcessMemoryInfo(win.GetCurrentProcess(),&m,m.cb) { return int(m.WorkingSetSize) }
    return 0
}
