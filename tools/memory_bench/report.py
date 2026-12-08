"""Group comparable samples and report medians, ranges and structural drift."""
import argparse
from collections import defaultdict
import json
from pathlib import Path
from statistics import median

from monitor import MIB


def group_samples(paths):
    groups = defaultdict(list)
    for path in paths:
        with path.open(encoding="utf8") as f:
            meta = json.loads(next(f))
            for line in f:
                row = json.loads(line)
                ds = row["dataset"]
                key = (ds["name"], ds["lines"], ds["sha256"], row["mode"],
                       row.get("cache", "-"), meta["binaries"][row["mode"]],
                       json.dumps(meta["hardware"], sort_keys=True))
                groups[key].append(row)
    return groups


def spread(values):
    return dict(median=median(values), low=min(values), high=max(values))


def summary(key, rows):
    name, lines, sha, mode, cache, binary, hardware = key
    good = [r for r in rows if r["status"] == "ok"]
    result = dict(name=name, lines=lines, sha256=sha, mode=mode, cache=cache, binary=binary,
                  hardware=json.loads(hardware), n=len(good),
                  excluded=[r.get("reason", r["status"]) for r in rows if r["status"] != "ok"])
    if not good:
        return result
    for field in ("wall_ns", "cpu_ns", "peak_bytes", "cache_bytes", "search_busy", "order_busy"):
        if all(field in r for r in good):
            result[field] = spread([r[field] for r in good])
    engines = [r["engine"] for r in good]
    for field in ("complete_ns", "first_usable_ns", "retained_rss_bytes"):
        result[field] = spread([e[field] for e in engines])
    if mode == "desktop":
        result["ui"] = {k: spread([r["ui"][k] for r in good])
                        for k in ("ready_ms", "frame_max_ms", "frame_p95_ms", "loading_frames")}
    for section in ("times_ns", "counts", "calls"):
        result[section] = {k: spread([e[section][k] for e in engines]) for k in engines[0][section]}
    result["structure"] = {k: v for k, v in engines[0].items()
                           if k not in ("complete_ns", "first_usable_ns", "retained_rss_bytes",
                                        "arena_blocks", "arena_large_allocations", "times_ns", "counts", "calls")}
    result["drift"] = [k for k, v in result["structure"].items() if any(e[k] != v for e in engines)]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="+", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    results = [summary(k, v) for k, v in group_samples(args.logs).items()]
    if args.json:
        print(json.dumps(results, indent=2))
        return
    print("dataset LOC mode cache n first_ms complete_ms [min,max] CPU_ms peak_MiB retained_MiB cache_MiB notes")
    for r in results:
        def med(field, scale=1e6):
            return round(r[field]["median"]/scale, 2)
        print(r["name"], r["lines"], r["mode"], r["cache"], r["n"], end=" ")
        if r["n"]:
            t = r["complete_ns"]
            print(med("first_usable_ns"), med("complete_ns"), f'[{t["low"]/1e6:.2f},{t["high"]/1e6:.2f}]',
                  med("cpu_ns"), *(med(k, MIB) for k in ("peak_bytes","retained_rss_bytes","cache_bytes")),
                  "drift="+",".join(r["drift"]) if r["drift"] else "", end=" ")
        print(*r["excluded"])


if __name__ == "__main__":
    main()
