"""Build and measure the same isolated query experiment on two engine revisions."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "tools/memory_bench"))
from datasets import fingerprint, generate, snapshot
from monitor import MIB, WINDOWS, measure, memory
from run import BUILD, hardware, lock_file

sys.path.insert(0, str(ROOT / "tools/memory_baseline/equivalence"))
from run_suite import PIN, reference_tree


def workload(folder, name):
    folder.mkdir()
    if name in ("recursive", "receivers"):
        generate(folder, name, 10000)
    elif name == "mutual":
        lines = ["package mutual",
                 "a :: proc(p: ^int, n: int) -> ^int { if n <= 0 { return p }; return b(p,n-1) }",
                 "b :: proc(p: ^int, n: int) -> ^int { return a(p,n-1) }"]
        for i in range(64):
            lines.append(f"entry{i} :: proc() {{ p:=new(int); q:=a(p,{i}); free(q) }}")
        (folder / "mutual.odin").write_bytes(("\n".join(lines)+"\n").encode())
    elif name == "relays":
        lines = ["package relays", "relay0 :: proc(p: ^int) -> ^int { return p }"]
        for n in range(1, 81):
            lines.append(f"relay{n} :: proc(p: ^int) -> ^int {{ return relay{n-1}(p) }}")
        for i in range(512):
            lines.append(f"caller{i} :: proc() {{ p:=new(int); q:=relay80(p); free(q) }}")
        (folder / "relay.odin").write_bytes(("\n".join(lines)+"\n").encode())
    else:
        snapshot(ROOT / "tests/fixtures" / name, folder)
    return fingerprint(folder)


def build(folder, reference):
    folder.mkdir()
    if reference:
        reference_tree(folder, PIN)
    else:
        shutil.copytree(ROOT/"src", folder/"src", ignore=shutil.ignore_patterns(".odviser", "build"))
        runtime = Path("tests/fixtures/memory_runtime")
        shutil.copytree(ROOT/runtime, folder/runtime)
    app = folder/"tools/memory_summaries"
    app.mkdir(parents=True)
    for file in ("main.odin", "summary.odin"):
        shutil.copyfile(HERE/file, app/file)
    exe = folder / ("probe.exe" if WINDOWS else "probe")
    subprocess.run(["odin", "build", app, "-o:speed", "-out:"+str(exe)], cwd=folder, check=True)
    return exe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--output", type=Path, default=BUILD / f"summaries-{time.time_ns()}.jsonl")
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("positive repeat required")
    BUILD.mkdir(parents=True, exist_ok=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        root = Path(tmp)
        binaries = {label: build(root/label, label=="reference") for label in ("reference", "current")}
        names = ("memory_call_fates", "memory_conditions", "memory_containers", "memory_field_versions",
                 "memory_indirect", "memory_async", "memory_borrows", "recursive", "receivers", "mutual", "relays")
        sources = {name: workload(root/name, name) for name in names}
        header = dict(reference=PIN, current=fingerprint(ROOT/"src"), prototype=fingerprint(HERE),
                      hardware=hardware(), flags=["-o:speed"], datasets=sources,
                      binaries={k: hashlib.sha256(v.read_bytes()).hexdigest() for k,v in binaries.items()})
        print(args.output, flush=True)
        with args.output.open("x", encoding="utf8") as out:
            print(json.dumps(header), file=out, flush=True)
            for rep in range(args.repeat):
                for name in names:
                    if rep==0 and name in ("relays", "mutual"):
                        subprocess.run(["odin", "check", root/name, "-no-entry-point"], check=True)
                    for label,exe in binaries.items():
                        if memory()[1] < 2200*MIB:
                            raise SystemExit("insufficient RAM before sample")
                        run = root/f"{label}-{name}-{rep}"
                        run.mkdir()
                        sample = measure([exe,root/name,str(rep%3)], run, 120,
                                         min(2048*MIB, memory()[1]//2), 1600*MIB)
                        sample.update(dataset=name, engine=label, repeat=rep)
                        log = (run/"output.log").read_text(encoding="utf8", errors="replace")
                        if sample["status"] == "ok":
                            data = json.loads(log)
                            if data["validation"]["checks"] != 3*data["seeds"]:
                                raise ValueError("missing comparisons")
                            if name=="relays" and (data["seeds"]!=512 or not data["summary"]["stats"]["hits"]
                                                   or not data["validation"]["verified_links"] or data["summary"]["stats"]["fallbacks"]):
                                raise ValueError("relay control lost coverage")
                            sample["result"] = data
                        print(json.dumps(sample), file=out, flush=True)
                        if sample["status"] != "ok":
                            raise SystemExit(str(sample)+"\n"+log[-1600:])
                    print(rep+1, name, flush=True)


if __name__ == "__main__":
    main()
