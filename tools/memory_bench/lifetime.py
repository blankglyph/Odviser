"""Run the repeated lifetime probe against private generated projects."""
import argparse
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path

from run import BUILD, FLAGS, ROOT, binary, fingerprint, generate, hardware, lock_file
from monitor import MIB, measure, memory


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--transfers", action="store_true", help="exercise experimental interprocedural transfers")
    parser.add_argument("--resident", action="store_true", help="Pin the last image through refresh and canceled replacements")
    parser.add_argument("--connected", action="store_true", help="Require resident checkpoint replay during refresh")
    args = parser.parse_args()
    flags = [*FLAGS, "-define:ODVISER_MEMORY_TRANSFERS=true"] if args.transfers else FLAGS
    if args.connected:
        flags = [*flags, "-define:ODVISER_MEMORY_CONNECTED=true"]
        args.resident = True
    if args.resident:
        flags = [*flags, "-define:ODVISER_MEMORY_ROWS=true"]
    BUILD.mkdir(parents=True, exist_ok=True)
    exe = binary("lifetime")
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        subprocess.run(["odin", "build", "tools/memory_lifetime", *flags, "-out:"+str(exe)],
                       cwd=ROOT, check=True)
        run_lifetime(exe, Path(tmp), flags, args.resident, args.output)


def run_lifetime(exe, folder, flags, resident, output):
    cmd = [exe]
    datasets = {}
    for shape in ("stores", "receivers"):
        src, work = folder/shape, folder/(shape+"-cache")
        src.mkdir()
        work.mkdir()
        generate(src, shape, 10000)
        datasets[shape] = fingerprint(src)
        cmd.extend([src, work])
    cap = min(3000*MIB, memory()[1]//2)
    result = measure(cmd, folder, 180, cap, 1800*MIB)
    log = (folder/"output.log").read_text(errors="replace")
    if result["status"] != "ok":
        raise SystemExit(str(result)+"\n"+log[-1200:])
    samples = []
    for line in log.splitlines():
        cycle, phase, start, ready, arena, retired, elapsed, obsolete = line.split()
        samples.append(dict(cycle=int(cycle), phase=phase, start=int(start), ready=int(ready),
                            arena=int(arena), retired=int(retired), elapsed_ns=int(elapsed),
                            obsolete_bytes=int(obsolete)))
    phases = ["fresh","refresh","cancel","cancel_search","cancel_hazards","cache","retired"]
    if resident:
        phases.insert(3, "cancel_link")
    if [(x["cycle"], x["phase"]) for x in samples] != [
            (i, p) for i in range(4) for p in phases]:
        raise SystemExit("Incomplete lifecycle")
    result.update(samples=samples, datasets=datasets, hardware=hardware(), flags=flags,
                  sha256=hashlib.sha256(exe.read_bytes()).hexdigest())
    with output.open("x") as f:
        json.dump(result, f, indent=2)
        f.write("\n")
    print(result["status"], result["peak_bytes"], len(samples))


if __name__ == "__main__":
    main()
