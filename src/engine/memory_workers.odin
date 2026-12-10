package engine

import "core:os"

// A sample controls admission of extra readers only. Never reduce a search
// budget or discard work when the host is busy or telemetry is unavailable.
memory_available_mib :: proc() -> int {
    when ODIN_OS==.Windows || ODIN_OS==.Linux { return memory_host_mib() }
    else { return 0 }
}

when MEMORY_BENCH { bench_workers:int }

memory_worker_ceiling :: proc() -> int {
    when ODIN_OS==.JS { return 1 }
    else {
        cores:=max(1,os.get_processor_core_count())
        requested:=0
        when MEMORY_BENCH { requested=bench_workers }
        if requested>0 { return min(cores,requested) }
        // Reserve CPU for the editor and avoid oversubscribing the memory
        // intensive store walks. See the full-project sweep in memory-workers.md.
        return 1+(cores-1)/3
    }
}

// Scratch estimates are admission hints in MiB, not allocation limits.
// Count the calling thread once and reserve 2 GiB for unrelated growth.
memory_worker_plan :: proc(ceiling,tasks,grain,available,scratch:int)->int {
    if ceiling<=1 || tasks<=1 || available<=2048 { return 1 }
    return max(1,min(ceiling,tasks/max(1,grain),(available-2048)/max(1,scratch)))
}

memory_workers :: proc(tasks,grain,scratch:int)->int {
    if tasks/max(1,grain)<2 { return 1 }
    return memory_worker_plan(memory_worker_ceiling(),tasks,grain,memory_available_mib(),scratch)
}
