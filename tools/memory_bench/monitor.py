"""Observe a single process. All sizes are bytes and times are nanoseconds."""
import ctypes as c
import os
from pathlib import Path
import subprocess
import time

MIB = 1 << 20
WINDOWS = os.name == "nt"

if WINDOWS:
    kernel = c.WinDLL("kernel32", use_last_error=True)

    class Counters(c.Structure):
        _fields_ = [("size", c.c_uint32), ("faults", c.c_uint32),
                    ("sizes", c.c_size_t * 8)]

    def memory():
        # MEMORYSTATUSEX starts with two DWORDs followed by seven DWORDLONGs.
        m = (c.c_uint64 * 8)(64)
        if not kernel.GlobalMemoryStatusEx(c.byref(m)):
            raise c.WinError(c.get_last_error())
        return m[1], min(m[2], m[4])

    def sample(p):
        h = c.c_void_p(int(p._handle))
        times = [c.c_uint64() for _ in range(4)]
        if not kernel.GetProcessTimes(h, *map(c.byref, times)):
            raise c.WinError(c.get_last_error())
        cpu = (times[2].value + times[3].value) * 100
        m = Counters()
        if not kernel.K32GetProcessMemoryInfo(h, c.byref(m), c.sizeof(m)):
            if p.poll() is None:
                raise c.WinError(c.get_last_error())
        return cpu, m.sizes[0], m.sizes[1]
else:
    def memory():
        info = {line.split()[0]: int(line.split()[1]) * 1024
                for line in Path("/proc/meminfo").read_text().splitlines()}
        free = info["MemAvailable:"]
        group = Path("/sys/fs/cgroup")
        if (group / "memory.max").exists():
            limit = (group / "memory.max").read_text().strip()
            if limit != "max":
                free = min(free, int(limit) - int((group / "memory.current").read_text()))
        return info["MemTotal:"], free

    def sample(p):
        try:
            proc = Path("/proc") / str(p.pid)
            stats = (proc / "stat").read_text().rsplit(")", 1)[1].split()
            cpu = (int(stats[11]) + int(stats[12])) * 10**9 // os.sysconf("SC_CLK_TCK")
            rss = {s.split()[0]: int(s.split()[1]) * 1024
                   for s in (proc / "status").read_text().splitlines()
                   if s.startswith(("VmRSS:", "VmHWM:"))}
            return cpu, rss.get("VmHWM:", 0), rss.get("VmRSS:", 0)
        except (FileNotFoundError, ProcessLookupError):
            return 0, 0, 0


def measure(cmd, cwd, timeout, cap, reserve):
    log = cwd / "output.log"
    env = dict(os.environ, APPDATA=str(cwd), XDG_CONFIG_HOME=str(cwd))
    status = "ok"
    cpu = peak = last = 0
    start = time.monotonic_ns()
    with log.open("wb") as out:
        p = subprocess.Popen(cmd, cwd=cwd, env=env, stdout=out, stderr=subprocess.STDOUT,
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        try:
            while True:
                if WINDOWS:
                    if p.poll() is not None:
                        break
                else:
                    # Reap with wait4 so even a child shorter than one sample
                    # interval has its own CPU and RSS high-water readings.
                    pid, status_code, usage = os.wait4(p.pid, os.WNOHANG)
                    if pid:
                        p.returncode = os.waitstatus_to_exitcode(status_code)
                        cpu = round((usage.ru_utime + usage.ru_stime) * 1e9)
                        peak = max(peak, usage.ru_maxrss * 1024)
                        break
                used, high, current = sample(p)
                cpu, peak = max(cpu, used), max(peak, high, current)
                if current:
                    last = current
                if time.monotonic_ns() - start > timeout * 10**9:
                    status = "timeout"
                elif peak > cap or memory()[1] < reserve:
                    status = "memory_guard"
                if status != "ok":
                    break
                time.sleep(.025)
        finally:
            if p.poll() is None:
                p.kill()
            p.wait()
        if WINDOWS:
            used, high, _ = sample(p)
            cpu, peak = max(cpu, used), max(peak, high)
    if status == "ok" and p.returncode:
        status = "process_error"
    return dict(status=status, exit_code=p.returncode, wall_ns=time.monotonic_ns()-start,
                cpu_ns=cpu, peak_bytes=peak, last_sample_bytes=last)
