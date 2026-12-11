"""Run Odviser's read-only memory baseline. See docs/code/testing/memory-baseline.md."""

import argparse
from collections import Counter
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
BUILD = ROOT / "build" / "memory-baseline"
FIXTURE = ROOT / "tests" / "fixtures" / "memory_baseline"


def engine_fingerprint():
    digest = hashlib.sha256()
    for path in sorted((ROOT / "src" / "engine").glob("*.odin")):
        digest.update(path.name.encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def review(snapshot, cases, root):
    """An absent warning is evidence only if the reviewed site still exists."""
    results = {}
    for case in cases:
        file, proc = case["file"], case["proc"]
        scopes = [s for s in snapshot["scopes"] if (s["file"], s["name"]) == (file, proc)]
        lines = (root / file).read_text(encoding="utf-8-sig").splitlines()
        locations = [i for scope in scopes for i in range(scope["first"], scope["last"] + 1)
                     if i <= len(lines) and lines[i - 1].strip() == case["anchor"]
                     and ("next_line" not in case or i < len(lines) and lines[i].strip() == case["next_line"])]
        if len(locations) != 1:
            raise ValueError(f"{case['id']}: expected one indexed source anchor, found {len(locations)}")
        line = locations[0]
        def at_anchor(row):
            site = row["site"]
            return (site["file"], site["procedure"], site["line"]) == (file, proc, line)

        if case["kind"] == "Indirect_Targets":
            matches = [r for r in snapshot["indirect_calls"] if at_anchor(r) and r["operand"] == case["operand"]]
            def resolution(row):
                values = [target["file"] + "::" + target["procedure"] for target in row["project_targets"]]
                if row["reason"] != "Resolved":
                    values.append(row["reason"])
                return " + ".join(sorted(values))
            observed = " | ".join(sorted({resolution(row) for row in matches})) or "absent"
        elif case["kind"] == "Field_Ownership":
            matches = [row for row in snapshot["ownership"] if at_anchor(row) and row["field"] == case["field"]
                       and row["flag"] == case["flag"] and row["returns"] == case["returns"]]
            observed = " | ".join(sorted({row["state"] for row in matches})) or "absent"
        elif case["kind"] == "Allocator_Sources":
            matches = [row for row in snapshot["allocations"] if at_anchor(row)]
            if len(matches) != 1:
                raise ValueError(f"{case['id']}: expected one allocation, found {len(matches)}")
            allocators = {o["allocator"] or "(unknown)" for o in matches[0]["outcomes"]}
            observed = " | ".join(sorted(allocators)) or "(unknown)"
        else:
            matches = [row for row in snapshot["warnings"] if at_anchor(row) and row["kind"] == case["kind"]]
            observed = "absent"
            if matches:
                observed = "possible" if all(w["possible"] for w in matches) else "definite"
        if case["id"] in results:
            raise ValueError(f"Duplicate review ID {case['id']}")
        results[case["id"]] = dict(case, line=line, observed=observed, matching_rows=len(matches))
    return results


def compare(previous, current):
    for key in ("format", "dataset", "target", "include_tests"):
        if previous[key] != current[key]:
            raise ValueError(f"Cannot compare reports with different {key}")
    def behavior(row):
        if row is None:
            return None
        return (row["file"], row["proc"], row["kind"], row["expected"], row["observed"], row["matching_rows"])

    changes = []
    for key in sorted(previous["review"].keys() | current["review"].keys()):
        before = previous["review"].get(key)
        after = current["review"].get(key)
        if behavior(before) != behavior(after):
            changes.append(f"{key}: {behavior(before)} -> {behavior(after)}")
    return changes


def site_diff(previous, current):
    """Compare full rows, including related sites and each allocator/caller outcome."""
    changes = {}
    categories = ["warnings", "allocations", "resets"]
    for key in ("selectors", "ownership", "indirect_calls", "async_lifetimes", "allocator_interfaces", "boundaries"):
        if key in previous and key in current:
            categories.append(key)
    for category in categories:
        before, after = (Counter(json.dumps(row, sort_keys=True) for row in report[category])
                         for report in (previous, current))
        changes[category] = {
            side: [{"count": count, "row": json.loads(row)} for row, count in sorted(rows.items())]
            for side, rows in (("removed", before - after), ("added", after - before))
        }
    return changes


@contextmanager
def compiled_analyzer(output):
    """Build from the current tree with all compiler and analyzer output inside Odviser."""
    output = output.resolve()
    if not output.is_relative_to(ROOT):
        raise ValueError("The output directory must be under Odviser")
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output) as temp:
        env = dict(os.environ, TEMP=temp, TMP=temp, TMPDIR=temp)
        def command(arguments, **kwargs):
            return subprocess.run(arguments, cwd=temp, env=env, check=True, **kwargs)
        binary = Path(temp) / ("baseline.exe" if os.name == "nt" else "baseline")
        compiler = command(["odin", "version"], capture_output=True, text=True).stdout.strip()
        command(["odin", "build", str(HERE), "-o:speed", f"-out:{binary}"])

        def analyze(arguments):
            return command([str(binary), *arguments], stdout=subprocess.PIPE).stdout

        yield Path(temp), compiler, analyze


def run(args):
    dataset = "fixture"
    source = FIXTURE.resolve(strict=True)
    output = BUILD.resolve()
    if not source.is_dir() or not output.is_relative_to(ROOT) or output.is_relative_to(source) or source.is_relative_to(output):
        raise ValueError("The source must be a directory separate from the Odviser output directory")
    output.mkdir(parents=True, exist_ok=True)
    name = dataset + ("-with-tests" if args.include_tests else "") + ".json"
    previous = json.loads(args.compare.read_text(encoding="utf-8")) if args.compare else None
    # Unique build and temp paths allow concurrent runs; publish a complete report atomically.
    with compiled_analyzer(output) as (temp, compiler, analyze):
        raw = analyze([str(source), "include" if args.include_tests else "exclude"])
        data = json.loads(raw)
        # Odin encodes nil dynamic arrays as null. Expose empty collections consistently.
        for key in ("allocations", "warnings", "scopes", "resets", "selectors", "ownership", "indirect_calls", "async_lifetimes", "boundaries"):
            data[key] = data[key] or []
        data["allocator_interfaces"] = data.get("allocator_interfaces") or []
        for key in ("limited_reset_queries", "ordered_allocations", "limited_ownership_queries"):
            data["limits"][key] = sorted(data["limits"][key] or [], key=lambda site: json.dumps(site, sort_keys=True))
        for row in data["indirect_calls"]:
            for key in ("project_targets", "external_targets", "supplied_callbacks"):
                row[key] = sorted(row[key] or [], key=lambda item: json.dumps(item, sort_keys=True))
        for row in data["allocations"]:
            row["outcomes"] = sorted(row["outcomes"] or [], key=lambda item: json.dumps(item, sort_keys=True))
        for key in ("allocations", "warnings", "resets", "selectors", "ownership", "indirect_calls", "async_lifetimes", "boundaries"):
            data[key].sort(key=lambda item: json.dumps(item, sort_keys=True))
        data.update(format=1, dataset=dataset, compiler=compiler, engine_fingerprint=engine_fingerprint())
        hashes = data.pop("source_hashes")
        data["catalogued_project_files"] = len(hashes)
        data["source_fingerprint"] = hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()
        cases = json.loads((HERE / f"{dataset}.json").read_text(encoding="utf-8"))
        data["review"] = review(data, cases, source)
        del data["scopes"]
        def distinct_sites(sites):
            return len({(s["file"], s["line"], s["column"], s["text"]) for s in sites})

        data["allocation_instances"] = len(data["allocations"])
        data["allocation_sites"] = distinct_sites(row["site"] for row in data["allocations"])
        data["reset_instances"] = len(data["resets"])
        data["reset_sites"] = distinct_sites(data["resets"])
        data["warning_rows"] = len(data["warnings"])
        changes = compare(previous, data) if previous is not None else []
        if previous is not None:
            delta = {"review_changes": changes, "sites": site_diff(previous, data),
                     "previous_source": previous["source_fingerprint"], "current_source": data["source_fingerprint"]}
            delta_path = Path(temp) / "changes.json"
            delta_path.write_text(json.dumps(delta, indent=2, sort_keys=True) + "\n", encoding="utf-8")
            delta_path.replace(output / f"changes-{name}")
        report = Path(temp) / "report.json"
        report.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        report.replace(output / name)

    print(f"{output / name}\n{data['target']}, {data['allocation_sites']} allocation sites ({data['allocation_instances']} instances), "
          f"{data['reset_sites']} reset sites ({data['reset_instances']} instances), {data['warning_rows']} warnings and notes")
    regressed = False
    for key, row in data["review"].items():
        print(f"{key}: expected {row['expected']}, observed {row['observed']} at {row['file']}:{row['line']}")
        # A known discrepancy can improve without changing the historical baseline.
        regressed |= row["observed"] not in (row["initial"], row["expected"])
        if previous and key in previous["review"]:
            prior = previous["review"][key]
            regressed |= prior["observed"] == prior["expected"] and row["observed"] != row["expected"]
    if previous is not None:
        print("\n".join(changes) if changes else "Reviewed site behaviors match the comparison report.")
        print(f"Full site comparison: {output / f'changes-{name}'}")
    if any(data["limits"].values()):
        print("A search reached its limit; see the report.", file=sys.stderr)
        return 1
    return int(regressed)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--include-tests", action="store_true", help="include active test procedures in memory analysis")
    parser.add_argument("--compare", type=Path, metavar="REPORT", help="compare reviewed sites with an earlier report")
    try:
        sys.exit(run(parser.parse_args()))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
