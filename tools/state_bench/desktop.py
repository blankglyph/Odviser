"""Measure State tabs and optional input explanations on disposable snapshots."""
import argparse
import json
import os
from pathlib import Path
from statistics import median, quantiles
import subprocess
import tempfile
import time

import effects
import pairs
from run import ROOT, fingerprint, snapshot


def environment(project, mode, inputs=""):
    return dict(os.environ, SDL_VIDEODRIVER="dummy", SDL_RENDER_DRIVER="software",
                ODVISER_STATE_SNAPSHOT=str(project), ODVISER_STATE_MODE=mode, ODVISER_STATE_INPUT=inputs)


def measure_desktop(exe, project, mode, inputs=""):
    log = subprocess.check_output([exe], cwd=ROOT, env=environment(project, mode, inputs),
                                  text=True, stderr=subprocess.STDOUT, timeout=120)
    result = {}
    for line in log.splitlines():
        if line.startswith(("source_p50_ms=", "mode=")):
            for item in line.split():
                k, value = item.split("=", 1)
                result[k] = float(value) if k.endswith("_ms") else (
                    value == "true" if value in ("true", "false") else value if k == "mode" else int(value))
    required = "first_label_ms" if inputs else "source_p95_ms"
    if required not in result or (mode != "idle" and result.get("mode") != mode):
        raise RuntimeError(log)
    return result


def measure_inputs(out, exe, project, dataset, repeats):
    """First desktop implementation. Keep absolute timings separate from direct-query pairs."""
    for label in ("ready", "cached", "preload", "deep"):
        source, data, mode, inputs = project, dataset, label, "project"
        if label == "deep":
            source, mode, inputs = project.parent / "chain", "ready", "deep"
            effects.generate_effects(source, "chain", 10000, seed=42)
            data = fingerprint(source)
        samples = []
        for i in range(repeats + 2):
            row = measure_desktop(exe, source, mode, inputs)
            # Each compiled benchmark checks its exact witness. Phase 5
            # reaches body_link's append one call before the Phase 4 store.
            allowed = (32,) if label == "deep" else (2, 3)
            if (row["builds"], row["queries"], row["syntax_pending"]) != (
                    1, 2, mode == "cached") or row["hops"] not in allowed or not row["badge_queries"]:
                raise ValueError(f"Unexpected input lifecycle: {row}")
            pairs.emit(out, workload="inputs-"+label, dataset=data, repeat=i+1,
                       warmup=i < 2, inputs=row)
            if i >= 2:
                samples.append(row)
        summary = {}
        metrics = ["first_label_ms", "second_input_ms", "explanation_ms"]
        if "field_first_ms" in samples[0]:
            metrics.extend(("field_first_ms", "field_cached_ms", "field_open_ms"))
        for metric in metrics:
            values = [sample[metric] for sample in samples]
            q1, mid, q3 = quantiles(values, method="inclusive") if repeats > 1 else values * 3
            summary[metric] = dict(median=mid, q1=q1, q3=q3)
        pairs.emit(out, workload="inputs-"+label, dataset=data, input_summary=summary)
        print(label, summary, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, help="measured runs (default 5, 7 pairs with --compare)")
    parser.add_argument("--project", type=Path, default=ROOT / "src",
                        help="Odviser source root containing engine/jobs.odin")
    parser.add_argument("--parameters", action="store_true",
                        help="also time Visual Code input labels and explanations on the candidate")
    pairs.arguments(parser)
    args = parser.parse_args()
    exes = pairs.binaries(parser, args)
    if args.repeat is None:
        args.repeat = 7 if exes else 5
    if args.repeat < 1 or not (args.project / "engine/jobs.odin").is_file():
        parser.error("Choose an Odviser source tree and a positive repeat count")
    build = ROOT / "build/state-bench"
    build.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="odviser-state-ui-") as tmp:
        project = Path(tmp) / "source"
        project.mkdir()
        snapshot(args.project, project)
        dataset = fingerprint(project)
        if exes:
            path = build / f"desktop-pairs-{time.time_ns()}.jsonl"
            print(path, flush=True)
            with path.open("x", encoding="utf-8") as out:
                pairs.header(out, exes, args, renderer="software", scope="active project", target="host")
                for mode in ("ready", "cached", "preload"):
                    def measure(exe):
                        row = measure_desktop(exe, project, mode)
                        if (row["builds"], row["queries"], row["syntax_pending"]) != (1, 2, mode == "cached"):
                            raise ValueError(f"Unexpected State lifecycle: {row}")
                        return row
                    pairs.measure_pairs(out, exes, mode, dataset, args.repeat, measure,
                                        ("first_paint_ms", "reused_paint_ms", "source_p95_ms", "results_p95_ms"))
                if args.parameters:
                    measure_inputs(out, exes[1], project, dataset, args.repeat)
            return
        exe = Path(tmp) / ("paint.exe" if os.name == "nt" else "paint")
        subprocess.run(["odin", "test", "src/app", "-o:speed", "-keep-executable", f"-out:{exe}",
                        "-define:ODVISER_STATE_BENCH=true", "-define:ODIN_TEST_NAMES=state_desktop_benchmark"],
                       cwd=ROOT, env=environment(project, "ready"), check=True)
        path = build / f"desktop-{time.time_ns()}.jsonl"
        print(path, flush=True)
        with path.open("x", encoding="utf-8") as out:
            print(json.dumps({"dataset": dataset, "renderer": "software", "flags": ["-o:speed"]}), file=out)
            for mode in ("ready", "cached", "preload"):
                samples = []
                for i in range(args.repeat):
                    row = measure_desktop(exe, project, mode)
                    print(json.dumps(dict(repeat=i+1, **row)), file=out, flush=True)
                    samples.append(row)
                print(mode, {k: median(x[k] for x in samples) for k in samples[0] if k.endswith("_ms")})
            if args.parameters:
                measure_inputs(out, exe, project, dataset, args.repeat)


if __name__ == "__main__":
    main()
