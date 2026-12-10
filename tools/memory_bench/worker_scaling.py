"""Summarize matching serial engine samples, including actual reader widths."""
import argparse
import json
from pathlib import Path
from statistics import median


def summarize(paths):
    groups = {}
    signature = None
    inventory = None
    for path in paths:
        header, *rows = map(json.loads, path.read_text(encoding="utf8").splitlines())
        width = header["workers"]
        if len(rows) != header["repeats"] or not rows:
            raise ValueError(f"{path}: expected one cold project per sample")
        for row in rows:
            if row["mode"] != "engine" or row["cache"] != "cold" or row["status"] != "ok":
                raise ValueError(f"{path}: not a successful cold engine sample")
            key = (header["hardware"], header["binaries"], header["flags"], row["dataset"])
            if signature is not None and signature != key:
                raise ValueError(f"{path}: mismatched build, machine or source")
            signature = key
            engine = row["engine"]
            counts = {k: engine[k] for k in (
                "files", "declarations", "allocations", "groups", "outcomes", "owners",
                "releases", "resets", "warnings", "limits")}
            if inventory is not None and inventory != counts:
                raise ValueError(f"{path}: inventory or limit drift, inspect raw observations")
            inventory = counts
            groups.setdefault(width, []).append(row)
    if 1 not in groups:
        raise ValueError("a single-reader control is required")

    def seconds(row):
        return row["engine"]["complete_ns"] / 1e9

    baseline = median(map(seconds, groups[1]))
    results = []
    for width in sorted(groups):
        rows = groups[width]
        times = list(map(seconds, rows))
        speedup = baseline / median(times)
        stages = {k: sorted({r["engine"]["storage"][k] for r in rows})
                  for k in rows[0]["engine"]["storage"] if k.endswith("_workers")}
        peaks = [max(widths) for widths in stages.values()]
        if width and max(peaks) > width:
            raise ValueError("reported reader width exceeds request")
        results.append(dict(requested=width or "adaptive", readers=stages,
                            seconds=times, median_s=median(times), speedup=speedup,
                            efficiency=speedup / width if width else None,
                            cpu_s=median(r["cpu_ns"] for r in rows) / 1e9,
                            peak_mib=max(r["peak_bytes"] for r in rows) / 2**20,
                            retained_mib=median(r["engine"]["retained_rss_bytes"] for r in rows) / 2**20,
                            cache_bytes=median(r["cache_bytes"] for r in rows)))
    return dict(dataset=signature[-1], binary=signature[1], inventory=inventory, scaling=results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path, nargs="+")
    print(json.dumps(summarize(parser.parse_args().samples), indent=2))
