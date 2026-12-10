"""Validate a complete run and print query medians in milliseconds."""
import argparse
from collections import defaultdict
import json
from pathlib import Path
from statistics import median


def report(path):
    header, *samples = map(json.loads, path.read_text(encoding="utf8").splitlines())
    if not samples:
        raise ValueError("no samples")
    groups = defaultdict(list)
    inventories = {}
    checks = links = 0
    for sample in samples:
        name = sample["dataset"]
        if sample["status"] != "ok":
            raise ValueError(f"{name}: {sample['status']}")
        result = sample["result"]
        validation = result["validation"]
        if validation["checks"] != 3 * result["seeds"] or not result["seeds"]:
            raise ValueError(f"{name}: missing validation")
        for mode in ("direct", "memo", "summary"):
            if any(result[mode][key] != validation[key] for key in ("hits", "limited")):
                raise ValueError(f"{name}: mismatched {mode} totals")
        inventory = (result["allocations"], result["seeds"], result["index_incomplete"],
                     validation["hits"], validation["limited"])
        if inventories.setdefault(name, inventory) != inventory:
            raise ValueError(f"{name}: inventory changed across revisions or repetitions")
        checks += validation["checks"]
        links += validation["verified_links"]
        groups[sample["engine"], name].append(sample)
    print(f"{len(samples)} samples, {checks} validated queries, {links} verified links")
    print("engine dataset seeds direct memo summary min max repeat_direct repeat_memo repeat_summary "
          "memo_KiB summary_KiB peak_MiB fallbacks")
    expected = sorted(s["repeat"] for s in samples if s["dataset"] == next(iter(header["datasets"]))
                      and s["engine"] == "reference")
    if len(expected) < 1 or expected != list(range(len(expected))):
        raise ValueError("missing or duplicate repetition")
    for engine in ("reference", "current"):
        for name in header["datasets"]:
            rows = groups[engine, name]
            if sorted(r["repeat"] for r in rows) != expected:
                raise ValueError(f"{name}: unmatched repetitions")
            results = [r["result"] for r in rows]
            first = [r["summary"]["first_ns"]/1e6 for r in results]
            times = [median(r[k]["first_ns"] for r in results)/1e6 for k in ("direct","memo","summary")]
            repeats = [median(r[k]["repeat_ns"] for r in results)/2e6 for k in ("direct","memo","summary")]
            sizes = [median(r[k]["retained_bytes"] for r in results)/1024 for k in ("memo","summary")]
            values = times + [min(first), max(first)] + repeats + sizes + [max(r["peak_bytes"] for r in rows)/2**20]
            print(engine, name, results[0]["seeds"], *(f"{x:.4f}" for x in values),
                  sum(r["summary"]["stats"]["fallbacks"] for r in results))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path)
    report(parser.parse_args().samples)
