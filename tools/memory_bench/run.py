"""Run serial, isolated release samples. See docs/code/testing/memory-benchmarks.md."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import time

from datasets import SIZES, SHAPES, fingerprint, generate, snapshot
from monitor import MIB, WINDOWS, measure, memory

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "build/memory-bench"
FLAGS = ["-o:speed", "-define:ODVISER_MEMORY_BENCH=true"]
TARGET = {"engine": "tools/memory_bench", "desktop": "src/app", "inspection": "src/app"}


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def hardware():
    if WINDOWS:
        import winreg
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE,
                            r"HARDWARE\DESCRIPTION\System\CentralProcessor\0") as key:
            cpu = winreg.QueryValueEx(key, "ProcessorNameString")[0]
    else:
        cpu = next((s.split(":", 1)[1].strip() for s in Path("/proc/cpuinfo").read_text().splitlines()
                    if s.startswith("model name")), platform.machine())
    return dict(cpu=cpu.strip(), logical=os.cpu_count(), ram_bytes=memory()[0],
                platform=platform.platform(), compiler=output("odin", "version"))


def binary(mode):
    return BUILD / (mode + (".exe" if WINDOWS else ""))


def build(mode):
    if mode == "inspection":
        with tempfile.TemporaryDirectory(prefix="odviser-inspect-") as td:
            root = Path(td)
            shutil.copytree(ROOT/"src", root/"src")
            shutil.copytree(ROOT/"tests/fixtures/memory_runtime", root/"tests/fixtures/memory_runtime")
            app = root/"src/app"
            main = app/"main.odin"
            main.write_text(main.read_text(encoding="utf8").replace("main :: proc() {", "interactive_main :: proc() {"), encoding="utf8")
            driver = (ROOT/"tools/memory_bench/main.odin").read_text().replace("../../src/engine", "../engine")
            start = driver.index("        if !hit {")
            end = driver.index("        if e.count_changed_sources", start)
            driver = driver[:start]+"""        lookup:e.Memory_Evidence_Index
        if hit {
            lookup=e.memory_evidence_index(&idx,&overview)
        } else {
            idx=e.build_cleanup_index(&c,increment=&inc)
            overview=e.memory_overview(&idx,&c,prepared=&lookup)
        }
        lookup.index=&idx; lookup.overview=&overview
        clock:=e.bench_now()
        model:=build_memory_map(&idx,&overview)
        e.bench_end(.map_build,clock)
        e.bench_add(.map_outcomes,model.total)
"""+driver[end:]
            emit = driver.index("        e.bench_emit")
            driver = driver[:emit]+"        inspection_queries(&c,&idx,&overview,lookup)\n"+driver[emit:]
            (app/"inspect.odin").write_text(driver+"\n"+(ROOT/"tools/memory_bench/inspection.odin.in").read_text())
            subprocess.run(["odin", "build", TARGET[mode], *FLAGS, "-out:"+str(binary(mode))], check=True, cwd=root)
    else:
        subprocess.run(["odin", "build", TARGET[mode], *FLAGS, "-out:"+str(binary(mode))],
                       check=True, cwd=ROOT)
    if WINDOWS and mode != "engine":
        vendor = Path(output("odin", "root")) / "vendor/sdl3"
        for dll in ("SDL3.dll", "ttf/SDL3_ttf.dll"):
            shutil.copy2(vendor / dll, BUILD)


def lock_file(f):
    if WINDOWS:
        import msvcrt
        msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
    else:
        import fcntl
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)


def cases(args):
    if args.odviser:
        yield "odviser", ROOT / "src", 0
    for spec in args.project:
        name, path = spec.split("=", 1)
        yield name, Path(path).resolve(strict=True), 0
    for size in sorted(set(args.sizes)):
        yield "scale", None, size
    for shape in args.shapes:
        yield shape, None, args.shape_lines


def run_one(mode, folder, warm, args, *, engine_exe=None):
    work, source = folder / "work", folder / "source"
    profile = folder / ("warm.json" if warm else "cold.json")
    cmd = [engine_exe or binary(mode), source, work] if mode != "desktop" else [
        binary(mode), "--explore", source, "--profile-memory", "--profile-frames", "4",
        "--profile-output", profile]
    if args.workers:
        cmd.append(str(args.workers))
    available = memory()[1]
    cap = min(args.max_mib * MIB, available * args.available_percent // 100)
    row = dict(mode=mode, cache="warm" if warm else "cold", cap_bytes=cap)
    if available < (args.reserve_mib + 256)*MIB or shutil.disk_usage(folder).free < 2*1024*MIB:
        return dict(row, status="preflight_guard")
    row.update(measure(cmd, folder, args.timeout, cap, args.reserve_mib*MIB))
    row["cache_files"] = {p.relative_to(folder).as_posix(): p.stat().st_size for p in folder.rglob("*.bin")}
    row["cache_bytes"] = sum(row["cache_files"].values())
    if row["status"] == "ok":
        lines = (folder / "output.log").read_text(errors="replace").splitlines()
        payload = [s.removeprefix("ODVISER_BENCH ") for s in lines if s.startswith("ODVISER_BENCH ")]
        if len(payload) != 1:
            row["status"] = "missing_report"
        else:
            report = row["engine"] = json.loads(payload[0])
            if report["cache_hit"] != warm:
                row["status"] = "unexpected_cache"
            if not report["files"] or not report["complete_ns"] or report["errors"]:
                row["status"] = "invalid_catalog"
            if mode == "inspection" and not validate_inspection(report):
                row["status"] = "missing_inspection"
            if mode == "desktop":
                if profile.exists():
                    row["ui"] = json.loads(profile.read_text())["memory"]
                else:
                    row["status"] = "missing_profile"
            for kind in ("order", "search"):
                slots = report["counts"][kind+"_slots_ns"]
                if slots:
                    row[kind+"_busy"] = report["times_ns"][kind+"_tasks"] / slots
    if row["status"] != "ok":
        with (folder / "output.log").open(errors="replace") as log:
            print(log.read(300), flush=True)
    return row


def validate_inspection(report):
    calls = report["calls"]
    required = ["map_build", "first_lookup"]
    if report["outcomes"]:
        required += ["first_outcome", "repeat_outcome"]
    if report["warnings"]:
        required.append("first_warning")
    if report["resets"]:
        required += ["first_reset", "reset_dispatch"]
    return (report["counts"].get("map_outcomes") == report["outcomes"]
            and all(calls.get(name) == 1 for name in required))


def validate_shape(shape, lines, engine):
    # Check that the intended work survived discovery and lowering. Treat
    # differences as a fixture review signal, never as a performance win.
    if shape == "guards":
        files = lines // 1000
        return (engine["allocations"] == 166 * files and engine["releases"] == 331 * files
                and engine["conditions"] >= min(100000, 4 * 166 * files))
    if shape == "allocators":
        files = lines // 1000
        return (engine["groups"] >= 15 * files and engine["allocations"] >= 2 * files
                and engine["releases"] >= files and engine["outcomes"] >= 15 * files)
    if shape == "receivers":
        sites = lines // 1000 * 166
        # Cached loads restore graph rows without running the solver. The runner
        # also checks the complete structural inventory against the fresh build.
        built = (engine["counts"]["point_items"] >= 3 * sites
                 and engine["counts"]["slots"] >= sites and engine["counts"]["field_summaries"] >= sites)
        return (engine["allocations"] == sites and engine["releases"] == sites
                and engine["fields"] >= sites * 2 and (built or engine.get("cache_hit", False)))
    if shape == "callers":
        files = lines // 1000
        return (engine["allocations"] == 2 * files and engine["outcomes"] >= 300 * files
                and engine["releases"] >= 200 * files)
    if shape == "stores":
        destinations = lines // 1000 * 99
        return (engine["owners"] >= destinations and engine["releases"] >= destinations
                and engine["stores"] >= destinations and engine["allocations"] >= destinations)
    sites = lines // 1000 * 27
    if engine["allocations"] != sites or engine["releases"] != sites:
        return False
    if shape == "records":
        return engine["fields"] >= 14 * sites
    if shape in ("connected", "aliases"):
        return engine["edges"] > 10 * sites
    if shape in ("recursive", "deep", "shared"):
        return engine["edges"] > 3 * sites
    return True


def compare_cache(cold, warm):
    # Structural smoke check only. Per-site equivalence belongs to phase 4.
    keys = ("files", "declarations", "values", "edges", "fields", "allocations",
            "outcomes", "releases", "reads", "stores", "resets", "owners",
            "groups", "warnings", "limits")
    return [key for key in keys if cold[key] != warm[key]]


def execute(args, out):
    def record(data):
        print(json.dumps(data, sort_keys=True, separators=(",", ":")), file=out, flush=True)
    record(dict(schema=1, hardware=hardware(), flags=FLAGS, unix_time=int(time.time()),
                head=output("git", "rev-parse", "HEAD"), src=fingerprint(ROOT/"src"),
                workers=args.workers, timeout=args.timeout, repeats=args.repeat, reserve_mib=args.reserve_mib, available_percent=args.available_percent,
                binaries={m: hashlib.sha256(binary(m).read_bytes()).hexdigest() for m in args.mode}))
    blocked = {}
    failures = 0
    for name, path, lines in cases(args):
        with tempfile.TemporaryDirectory(prefix="odviser-corpus-") as tmp:
            root = Path(tmp)
            if path:
                snapshot(path, root)
            else:
                generate(root, name, lines)
            dataset = dict(name=name, **fingerprint(root))
            for mode in args.mode:
                if not path and name == "scale" and mode in blocked:
                    record(dict(dataset=dataset, mode=mode, status="skipped", reason=blocked[mode]))
                    continue
                for rep in range(args.repeat):
                    with tempfile.TemporaryDirectory(prefix="odviser-sample-") as tmp2:
                        folder = Path(tmp2)
                        shutil.copytree(root, folder/"source")
                        (folder/"work").mkdir()
                        for warm in ([False, True] if args.warm else [False]):
                            try:
                                row = run_one(mode, folder, warm, args)
                            except KeyboardInterrupt:
                                record(dict(dataset=dataset, repeat=rep+1, mode=mode,
                                            cache="warm" if warm else "cold", status="cancelled"))
                                raise
                            if not path and row["status"] == "ok" and not validate_shape(name, lines, row["engine"]):
                                row["status"] = "unexpected_workload"
                            if row["status"] == "ok" and args.warm:
                                if not warm:
                                    cold = row["engine"]
                                    if not cold["counts"]["memory_saves"]:
                                        row["status"] = "cache_not_saved"
                                else:
                                    drift = compare_cache(cold, row["engine"])
                                    if drift:
                                        row.update(status="cache_drift", drift=drift)
                            record(dict(dataset=dataset, repeat=rep+1, **row))
                            print(name, dataset["lines"], mode, row["cache"], rep+1, row["status"],
                                  round(row.get("engine", {}).get("complete_ns", 0)/1e9, 3),
                                  round(row.get("peak_bytes", 0)/MIB), flush=True)
                            if row["status"] != "ok":
                                failures += 1
                                break
                    if row["status"] in ("memory_guard", "preflight_guard", "timeout"):
                        if not path and name == "scale":
                            blocked[mode] = f'{lines} lines {row["status"]}'
                        break
    return int(bool(failures))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--odviser", action="store_true")
    parser.add_argument("--project", action="append", default=[], metavar="NAME=PATH")
    parser.add_argument("--sizes", type=int, nargs="+", default=[])
    parser.add_argument("--shapes", nargs="+", choices=SHAPES, default=[])
    parser.add_argument("--shape-lines", type=int, default=10000)
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--mode", nargs="+", choices=TARGET, default=["engine"])
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--workers", type=int, default=0, help="engine worker ceiling, 0 for adaptive")
    parser.add_argument("--warm", action="store_true")
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--max-mib", type=int, default=8192)
    parser.add_argument("--reserve-mib", type=int, default=1536)
    parser.add_argument("--available-percent", type=int, default=55,
                        help="cap each sample at 1–75 percent of initially available RAM, still enforcing the absolute cap and live reserve")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--raw-memory", action="store_true", help="compare partition storage without LZ4")
    parser.add_argument("--output", type=Path, default=BUILD/f"samples-{time.time_ns()}.jsonl")
    args = parser.parse_args()
    if args.raw_memory:
        if args.skip_build:
            parser.error("--raw-memory requires building the comparison executable")
        FLAGS.append("-define:ODVISER_MEMORY_COMPRESS=false")
    if args.workers < 0 or (args.workers and "desktop" in args.mode):
        parser.error("--workers requires engine or inspection mode and a nonnegative count")
    if not 1 <= args.available_percent <= 75:
        parser.error("--available-percent must be between 1 and 75")
    if args.all:
        args.odviser, args.sizes, args.shapes = True, SIZES, SHAPES
    if min(args.repeat, args.timeout, args.max_mib, args.reserve_mib) <= 0 or not list(cases(args)):
        parser.error("choose workloads and positive budgets")
    BUILD.mkdir(parents=True, exist_ok=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with (BUILD/"runner.lock").open("w+b") as lock:
        lock_file(lock)
        if not args.skip_build:
            for mode in args.mode:
                build(mode)
        print(args.output, flush=True)
        with args.output.open("x", encoding="utf-8") as out:
            return execute(args, out)


if __name__ == "__main__":
    raise SystemExit(main())
