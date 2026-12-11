"""Publish release samples with paired medians and ranges; retain guarded and differing trials."""
import argparse
from collections import defaultdict
import gzip
import json
from pathlib import Path
from statistics import median

from readiness import MODES


MIB = 1024**2
MS = 10**6


def interval(values, scale=1):
    if not values:
        return "—"
    v = [x/scale for x in values]
    return f"{median(v):,.1f} [{min(v):,.1f}–{max(v):,.1f}]"


def table(lines, labels):
    lines.extend(["", "| " + " | ".join(labels) + " |", "|" + "---|"*len(labels)])


def add(lines, cells):
    lines.append("| " + " | ".join(map(str, cells)) + " |")


def check_resident(records):
    for r in records:
        if r.get("mode") != "resident":
            continue
        steps = r.get("steps", {k:r[k] for k in ("initial", "edited") if k in r})
        for label, step in steps.items():
            if step["cache_hit"]:
                continue
            c = step["counts"]
            if c["graph_emitted"] + c["partition_edges"] + c["external_shared"] != step["edges"]:
                raise ValueError(("incomplete edge accounting", r.get("case"), r["trial"], label))


def release_tables(records):
    groups = defaultdict(lambda: defaultdict(dict))
    guards = []
    differences = []
    for r in records:
        if "edited" in r:
            bucket = groups[r["case"]][r["mode"]]
            if r["trial"] in bucket:
                raise ValueError(("duplicate measurement", r["case"], r["mode"], r["trial"]))
            bucket[r["trial"]] = r
        elif "guard" in r:
            guards.append(r)
            groups[r["case"]]
        elif "structural_difference" in r or "drift" in r:
            differences.append(r)
    lines = ["# Phase 18B release measurements", "",
             "Each cell gives the median and the full observed range. Time is in milliseconds and storage is in MiB. "
             "Blank cells marked — have no completed measurement. The archive retains individual trials, limits and guard records."]
    measures = [
        ("Cold publication", lambda r:r["initial"]["publish_ns"], MS),
        ("Edited verified readiness", lambda r:r["edited"]["complete_ns"], MS),
        ("Edited publication", lambda r:r["edited"]["publish_ns"], MS),
        ("Edited index construction, including global linking", lambda r:r["edited"]["times_ns"]["index"], MS),
        ("Edited global linking", lambda r:r["edited"]["times_ns"]["linking"], MS),
        ("Edited procedure analysis", lambda r:r["edited"]["times_ns"]["procedures"], MS),
        ("Edited overview", lambda r:r["edited"]["times_ns"]["overview"], MS),
        ("Edited cache save", lambda r:r["edited"]["times_ns"]["memory_save"], MS),
        ("Prior row image retirement", lambda r:r["edited"]["retire_ns"], MS),
        ("Both generations, process CPU including verification scans", lambda r:r["cpu_ns"], MS),
        ("Both generations, peak working set", lambda r:r["peak_bytes"], MIB),
        ("Edited retained working set", lambda r:r["edited"]["retained_rss_bytes"], MIB),
        ("Cache after edit", lambda r:r["cache_bytes"], MIB),
        ("Cold verified readiness", lambda r:r["initial"]["complete_ns"], MS),
        ("Cold index construction", lambda r:r["initial"]["times_ns"]["index"], MS),
        ("Cold retained working set", lambda r:r["initial"]["retained_rss_bytes"], MIB),
        ("Edited builder backing allocations", lambda r:r["edited"]["storage"]["builder"]["allocations"], 1),
    ]
    for title, get, scale in measures:
        lines.extend(["", "## "+title])
        table(lines, ["Dataset", *MODES])
        for case, modes in groups.items():
            add(lines, [case, *[interval([get(r) for r in modes[k].values()], scale) for k in MODES]])
    lines.extend(["", "## Resident minus ordinary in matched trials", "",
                  "Negative differences favor resident construction. A pair contributes only when both modes finished."])
    table(lines, ["Dataset", "Pairs", "Cold publication ms", "Edited publication ms", "Edited index ms",
                  "Peak MiB", "Edited retained MiB"])
    variation = []
    for case, modes in groups.items():
        resident, ordinary = modes["resident"], modes["ordinary"]
        ids = sorted(resident.keys() & ordinary.keys())
        def delta(get, scale):
            return interval([get(resident[i])-get(ordinary[i]) for i in ids], scale)
        add(lines, [case, len(ids), *[delta(measures[i][1], measures[i][2]) for i in (0,2,3,10,11)]])
        for mode, samples in modes.items():
            values = [r["edited"]["publish_ns"]/MS for r in samples.values()]
            if len(values)>1:
                variation.append(((max(values)-min(values))/median(values), case, mode, values))
    lines.extend(["", "## Edited resident graph work", "",
                  "The skipped bodies include portable leaves and the admitted checkpoint. Row counts cover both directions after freeze. "
                  "Attached edges and external seeds count distinct producer streams. Materialized and compared count events, including multiple supports."])
    table(lines, ["Dataset", "Walked / replayed", "Skipped producers", "Attached edges + external seeds", "Emitted / synthetic edges",
                  "Directional comparisons", "Reused rows", "Packed arcs", "Obsolete slab MiB"])
    for case, modes in groups.items():
        if not modes["resident"]:
            continue
        counts = [r["edited"]["counts"] for r in modes["resident"].values()]
        def c(name):
            return f"{median([r[name] for r in counts]):,.0f}"
        reuse = median(r["rows_forward_shared"]+r["rows_backward_shared"] for r in counts)
        add(lines, [case, c("body_walks")+" / "+c("body_replays"), c("graph_skipped"),
                    c("partition_edges")+" + "+c("external_shared"), c("graph_emitted")+" / "+c("graph_synthetic"),
                    c("graph_compared"), f"{reuse:,.0f}", c("graph_arcs_packed"),
                    interval([r["row_obsolete_bytes"] for r in counts], MIB)])
    lines.extend(["", "## Trial variation", "",
                  "These are the five largest relative spans in edited publication. Both observations stay in the results."])
    table(lines, ["Dataset", "Mode", "Span / median", "Samples ms"])
    for span, case, mode, values in sorted(variation, reverse=True)[:5]:
        add(lines, [case, mode, f"{100*span:.1f}%", ", ".join(f"{v:,.1f}" for v in values)])
    lines.extend(["", f"The runner recorded {len(guards)} guarded trials and {len(differences)} structural differences. "
                  "See individual records in the results archive and their interpretation in the evaluation."])
    return lines


def weight_tables(records):
    groups = defaultdict(list)
    for r in records:
        groups[r["case"]].append(r)
    lines = ["", "## Analysis-time-weighted coverage", "",
             "A separate release probe timed the fresh walks on the edited sources through the end of procedure analysis. "
             "The time share weights bodies the resident run replayed. Validation, decoding and linking still cost time."]
    table(lines, ["Dataset", "Replayed / total bodies", "Walk time ms", "Replayed share of walk time %"])
    for case, samples in groups.items():
        x = samples[0]
        add(lines, [case, f"{x['replayed']:,} / {x['bodies']:,}", interval([r["walk_ns"] for r in samples], MS),
                    interval([100*r["replay_weight_ns"]/r["walk_ns"] for r in samples])])
    return lines


def repair_tables(records):
    groups = defaultdict(lambda: defaultdict(dict))
    for r in records:
        if "edited" in r:
            groups[r["case"]][r["mode"]][r["trial"]] = r
    lines = ["", "## Isolated resident batch repair", "",
             "The previous implementation is 2d8cbf9. Both builds enable connected checkpoints and use the same input snapshots. "
             "Only completed pairs contribute. Detail counts cover temporary encodings avoided by the new batch."]
    for title, get, scale in [
        ("Field versions ms", lambda r:r["edited"]["times_ns"]["field_versions"], MS),
        ("Index ms", lambda r:r["edited"]["times_ns"]["index"], MS),
        ("Publication ms", lambda r:r["edited"]["publish_ns"], MS),
        ("Peak MiB", lambda r:r["peak_bytes"], MIB),
        ("Builder high water MiB", lambda r:r["edited"]["storage"]["builder"]["peak"], MIB),
    ]:
        lines.extend(["", "### "+title])
        table(lines, ["Dataset", "Pairs", "Temporary details avoided", "Previous", "Repaired", "Paired change"])
        for case, modes in groups.items():
            before, after = modes["previous"], modes["resident"]
            ids = sorted(before.keys() & after.keys())
            if not ids:
                continue
            details = median(after[i]["edited"]["counts"]["graph_batch_details_avoided"] for i in ids)
            add(lines, [case, len(ids), f"{details:,.0f}", interval([get(before[i]) for i in ids], scale),
                        interval([get(after[i]) for i in ids], scale), interval([get(after[i])-get(before[i]) for i in ids], scale)])
    return lines


def edit_tables(records):
    groups = defaultdict(lambda: defaultdict(list))
    for r in records:
        for label, step in r.get("steps", {}).items():
            groups[label][r["mode"]].append(step)
    lines = ["", "## Consecutive edits and process restart", "",
             "Times include verification and any required cache publication. The restart opens the last on-disk generation "
             "in a new process. Clean reconstruction still runs its normal full analysis and save."]
    table(lines, ["Edit", *MODES])
    for label, modes in groups.items():
        add(lines, [label, *[interval([r["published_ns"] for r in modes[k]], MS) for k in MODES]])
    return lines


def confirmation_tables(records):
    groups = defaultdict(lambda: defaultdict(dict))
    for r in records:
        if "edited" in r:
            groups[r["case"]][r["mode"]][r["trial"]] = r
    lines = ["", "## Post-repair five-way confirmation", "",
             "These are separate six-block measurements with the repaired engine. "
             "The last column gives the resident minus ordinary change within each matched trial."]
    for title, get, scale in [
        ("Cold publication ms", lambda r:r["initial"]["publish_ns"], MS),
        ("Edited index ms", lambda r:r["edited"]["times_ns"]["index"], MS),
        ("Edited publication ms", lambda r:r["edited"]["publish_ns"], MS),
        ("Peak MiB", lambda r:r["peak_bytes"], MIB),
        ("Edited retained MiB", lambda r:r["edited"]["retained_rss_bytes"], MIB),
    ]:
        lines.extend(["", "### "+title])
        table(lines, ["Dataset", *MODES, "Paired change"])
        for case, modes in groups.items():
            ids = sorted(modes["resident"].keys() & modes["ordinary"].keys())
            paired = [get(modes["resident"][i])-get(modes["ordinary"][i]) for i in ids]
            add(lines, [case, *[interval([get(r) for r in modes[k].values()], scale) for k in MODES],
                        interval(paired, scale)])
    return lines


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--pairs", type=Path, required=True)
    p.add_argument("--history", type=Path)
    p.add_argument("--weights", type=Path)
    p.add_argument("--repair", type=Path)
    p.add_argument("--confirmation", type=Path)
    p.add_argument("--extra", nargs="*", type=Path, default=[])
    p.add_argument("--tables", type=Path, required=True)
    p.add_argument("--archive", type=Path, required=True)
    args = p.parse_args()
    inputs = {"pairs":args.pairs}
    for name in ("history", "weights", "repair", "confirmation"):
        if path := getattr(args, name):
            inputs[name] = path
    for path in args.extra:
        if path.stem in inputs:
            p.error("duplicate extra series")
        inputs[path.stem] = path
    batches = {}
    for name, path in inputs.items():
        content = path.read_text(encoding="utf8")
        batches[name] = ([json.loads(content)] if path.suffix==".json" else
                         [json.loads(line) for line in content.splitlines()])
        check_resident(batches[name])
    lines = release_tables(batches["pairs"])
    if "history" in batches:
        lines.extend(edit_tables(batches["history"]))
    if "weights" in batches:
        lines.extend(weight_tables(batches["weights"]))
    if "repair" in batches:
        lines.extend(repair_tables(batches["repair"]))
    if "confirmation" in batches:
        lines.extend(confirmation_tables(batches["confirmation"]))
    args.tables.write_text("\n".join(lines)+"\n", encoding="utf8")
    with args.archive.open("wb") as dst, gzip.GzipFile(filename="", mode="wb", fileobj=dst, mtime=0) as out:
        for series, batch in batches.items():
            for r in batch:
                out.write((json.dumps({"series":series, **r}, separators=(",", ":"))+"\n").encode())


if __name__ == "__main__":
    main()
