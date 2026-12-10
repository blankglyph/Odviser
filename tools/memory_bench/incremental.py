"""Paired edit latency on one isolated source root and two rolling caches."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

from run import BUILD, FLAGS, ROOT, compare_cache, fingerprint, generate, hardware, lock_file, output, run_one


def edits(source, lines, shape="scale"):
    generate(source, shape, lines)
    shared = source/"shared.odin"
    shared.write_bytes(b"package corpus\nRecord :: struct { p: ^int }\nmake_shared :: proc() -> ^int { return new(int, context.allocator) }\n")
    files = sorted(source.glob("part_*.odin"))
    for i, file in enumerate(files):
        with file.open("ab") as f:
            f.write(f"use_{i} :: proc() {{ r:=Record{{p=make_shared()}}; free(r.p) }}\n".encode())
    yield "initial"
    yield "unchanged"
    last = files[-1]
    last.write_bytes(last.read_bytes()+b"// no change to any location\n")
    yield "comment"
    stamp = last.stat()
    old = last.read_bytes()
    new = old.replace(b"    defer free(p)", b"    p^ = n       ", 1)
    assert old != new and len(old) == len(new)
    last.write_bytes(new)
    os.utime(last,ns=(stamp.st_atime_ns,stamp.st_mtime_ns))
    yield "local"
    first = files[0]
    # Change value and proof numbering before every other procedure.
    first.write_bytes(first.read_bytes().replace(b"    p := new(int)", b"    tmp := new(int); free(tmp)\n    p := new(int)", 1))
    yield "early"
    shared.write_bytes(shared.read_bytes().replace(b"p: ^int", b"p: ^int, other: ^int"))
    yield "layout"
    shared.write_bytes(shared.read_bytes().replace(b"context.allocator",b"context.temp_allocator"))
    yield "allocator"
    for file in files:
        file.write_bytes(file.read_bytes().replace(b"step_",b"moved_step_").replace(b"p^ = n",b"p^ = n + 1"))
    yield "refactor"


def compile_pair(tmp, revision):
    exes = {}
    for label in ("previous", "incremental"):
        folder = ROOT
        if label == "previous":
            folder = tmp/"reference"
            zip_path = tmp/"before.zip"
            subprocess.run(["git","archive","--format=zip","-o",zip_path,revision,"src","tools/memory_bench"],cwd=ROOT,check=True)
            with zipfile.ZipFile(zip_path) as archive:
                archive.extractall(folder)
        exe = tmp/(label+(".exe" if os.name=="nt" else ""))
        subprocess.run(["odin","build","tools/memory_bench",*FLAGS,"-out:"+str(exe)],cwd=folder,check=True)
        exes[label] = exe
    return exes


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--lines", type=int, default=100000)
    p.add_argument("--repeat", type=int, default=3)
    p.add_argument("--reference", default="aaf6248")
    p.add_argument("--shape", choices=("scale","connected"), default="scale")
    p.set_defaults(timeout=180, workers=0, max_mib=6000, reserve_mib=1800, available_percent=60)
    args = p.parse_args()
    if args.repeat < 1 or args.lines<1000 or args.lines%1000 or args.lines>1000000:
        p.error("use positive repetitions and 1K to 1M lines in 1K increments")
    BUILD.mkdir(parents=True, exist_ok=True)
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory(prefix="odviser-latency-") as tmp:
        lock_file(lock)
        revision = output("git","rev-parse","--verify","--end-of-options",args.reference+"^{commit}")
        exes = compile_pair(Path(tmp), revision)
        prior_incremental = (Path(tmp)/"reference/src/engine/memory_incremental.odin").exists()
        with args.output.open("x") as log:
            print(json.dumps(dict(hardware=hardware(), shape=args.shape, flags=FLAGS, reference=revision, candidate=fingerprint(ROOT/"src"),
                                  binaries={k:hashlib.sha256(v.read_bytes()).hexdigest() for k,v in exes.items()})),file=log)
            for rep in range(args.repeat):
                with tempfile.TemporaryDirectory(dir=tmp) as folder:
                    folder = Path(folder)
                    src = folder/"source"
                    src.mkdir()
                    for label in exes:
                        (folder/label).mkdir()
                    for step, edit in enumerate(edits(src,args.lines,args.shape)):
                        dataset = fingerprint(src)
                        results = []
                        for label in list(exes)[::(-1 if (step+rep)%2 else 1)]:
                            cache = folder/label
                            cache.rename(folder/"work")
                            hit = edit=="unchanged" or edit=="comment" and (label=="incremental" or prior_incremental)
                            row = run_one("engine",folder,hit,args,engine_exe=exes[label])
                            (folder/"work").rename(cache)
                            # Count just this variant's cache, never the sibling.
                            row["cache_files"] = {k:v for k,v in row["cache_files"].items() if k.startswith("work/")}
                            row["cache_bytes"] = sum(row["cache_files"].values())
                            row.update(variant=label, edit=edit, repeat=rep, dataset=dataset)
                            print(json.dumps(row,separators=(",",":")),file=log,flush=True)
                            if row["status"]!="ok":
                                raise SystemExit(f"{edit} {label}: {row['status']}")
                            report = row["engine"]
                            if not hit and not report["counts"]["memory_saves"]:
                                raise SystemExit("publication failed")
                            results.append(report)
                            print(rep,edit,label,round(row["wall_ns"]/1e9,3),flush=True)
                        drift = compare_cache(*results)
                        if drift:
                            raise SystemExit(f"review structural drift at {edit}: {drift}")


if __name__ == "__main__":
    main()
