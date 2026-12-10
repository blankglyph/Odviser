"""Paired, isolated cold-start measurements of the production transfer paths."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

from run import (BUILD, FLAGS, ROOT, WINDOWS, fingerprint, generate, hardware,
                 lock_file, run_one, snapshot)


def relays(folder):
    lines = ["package relays", "r0 :: proc(p:^int)->^int { return p }"]
    for i in range(1, 41):
        lines.append(f"r{i} :: proc(p:^int)->^int {{ return r{i-1}(p) }}")
    for i in range(192):
        lines += [f"make{i} :: proc()->^int {{ return r40(new(int)) }}",
                  f"use{i} :: proc() {{ p:=make{i}(); free(p); q:=make{i}(); _=q^ }}"]
    (folder/"relays.odin").write_bytes(("\n".join(lines)+"\n").encode())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--project", type=Path, help="additional frozen source directory")
    parser.add_argument("--pilot", type=Path, help="sample one existing instrumented executable")
    parser.add_argument("--workers", type=int, default=0)
    parser.add_argument("--timeout", type=int, default=300)
    parser.add_argument("--reserve-mib", type=int, default=1800)
    parser.set_defaults(max_mib=8192, available_percent=75)
    args = parser.parse_args()
    if min(args.timeout,args.repeat,args.reserve_mib)<1 or args.workers<0:
        parser.error("invalid repetition count, worker count or guard")
    BUILD.mkdir(parents=True, exist_ok=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        root = Path(tmp)
        modes = {}
        if args.pilot:
            modes["pilot"] = args.pilot.resolve(strict=True)
        else:
            for mode in ("off","on"):
                exe = root/(mode+".exe" if WINDOWS else mode)
                flag = "-define:ODVISER_MEMORY_TRANSFERS="+("true" if mode=="on" else "false")
                subprocess.run(["odin","build","tools/memory_bench",*FLAGS,flag,"-out:"+str(exe)],
                               cwd=ROOT, check=True)
                modes[mode] = exe
        names = ["memory_transfers","memory_call_fates","memory_conditions","memory_field_versions",
                 "memory_indirect","memory_overloads","memory_async","memory_borrows",
                 "allocators","receivers","recursive","stores","relays"]
        if args.project:
            names.append("project")
        with args.output.open("x",encoding="utf8") as out:
            print(json.dumps(dict(machine=hardware(), flags=FLAGS, source=fingerprint(ROOT/"src"),
                                  repeats=args.repeat, workers=args.workers,
                                  binaries={m:hashlib.sha256(p.read_bytes()).hexdigest() for m,p in modes.items()})),
                  file=out, flush=True)
            for name in names:
                dataset = root/name
                dataset.mkdir()
                if name=="project":
                    snapshot(args.project.resolve(strict=True),dataset)
                elif name=="relays":
                    relays(dataset)
                    subprocess.run(["odin","check",dataset,"-no-entry-point"],check=True)
                elif name.startswith("memory_"):
                    snapshot(ROOT/"tests/fixtures"/name,dataset)
                else:
                    generate(dataset,name,10000)
                identity = fingerprint(dataset)
                control = None
                for rep in range(args.repeat):
                    for mode in (list(modes) if rep%2==0 else list(reversed(modes))):
                        with tempfile.TemporaryDirectory() as td:
                            folder = Path(td)
                            (folder/"work").mkdir()
                            snapshot(dataset, folder/"source")
                            row = run_one("engine",folder,False,args,engine_exe=modes[mode])
                            row.update(dataset=name, fingerprint=identity, variant=mode, repeat=rep)
                            print(json.dumps(row,separators=(",",":")),file=out,flush=True)
                            if row["status"]!="ok":
                                raise SystemExit(f"{name}: {row['status']}")
                            data = row["engine"]
                            inventory = [data[k] for k in ("allocations","outcomes","owners","warnings","releases","groups","resets","limits")]
                            if control is not None and inventory!=control:
                                raise SystemExit(f"{name}: observable inventory drift")
                            control = inventory
                            print(name,mode,rep,round(data["complete_ns"]/1e6,2),
                                  data["counts"]["transfer_hits"],flush=True)


if __name__=="__main__":
    main()
