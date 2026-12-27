"""Shared paired sampling for two prebuilt State executables."""
import hashlib
import json
import platform
from pathlib import Path
from statistics import median, quantiles
import subprocess


def arguments(parser):
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BASE", "CANDIDATE"),
                        help="alternate two prebuilt optimized executables, after two warm-up pairs")
    parser.add_argument("--revisions", nargs=2, metavar=("BASE_REV", "CANDIDATE_REV"))


def binaries(parser, args):
    if bool(args.compare) != bool(args.revisions):
        parser.error("supply --compare and --revisions together")
    if not args.compare:
        return
    if not all(p.is_file() for p in args.compare):
        parser.error("both executables must exist")
    return [p.resolve() for p in args.compare]


def emit(out, **row):
    print(json.dumps(row), file=out, flush=True)


def header(out, exes, args, **settings):
    builds = [dict(revision=rev, binary=exe.name, sha256=hashlib.sha256(exe.read_bytes()).hexdigest())
              for exe, rev in zip(exes, args.revisions)]
    emit(out, builds=builds, host=platform.node(), machine=platform.platform(),
         compiler=subprocess.check_output(["odin", "version"], text=True).strip(),
         flags=["-o:speed"], warmup_pairs=2, measured_pairs=args.repeat, **settings)


def measure_pairs(out, exes, label, dataset, repeats, measure, metrics):
    """Keep order and raw rows, including warm-ups. Differences are always candidate - base."""
    samples = []
    for i in range(repeats + 2):
        rows = [None, None]
        order = [0, 1] if i % 2 == 0 else [1, 0]
        for side in order:
            rows[side] = measure(exes[side])
        emit(out, workload=label, dataset=dataset, pair=i+1, warmup=i<2, order=order,
             baseline=rows[0], candidate=rows[1])
        if i >= 2:
            samples.append(rows)
    print(label, flush=True)
    summary = {}
    for key in metrics:
        left, right = ([pair[k][key] for pair in samples] for k in (0, 1))
        diff = [b-a for a, b in zip(left, right)]
        q1, mid, q3 = quantiles(diff, n=4, method="inclusive") if repeats > 1 else diff*3
        summary[key] = dict(baseline=median(left), candidate=median(right), delta=mid, q1=q1, q3=q3)
        print(f"  {key}: {median(left):g} -> {median(right):g}, delta {mid:+g} [{q1:g}, {q3:g}]")
    emit(out, workload=label, dataset=dataset, summary=summary)
