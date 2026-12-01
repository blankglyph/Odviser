"""Verify source-anchored memory expectations against a read-only Odin project."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

from run import ROOT, compiled_analyzer, engine_fingerprint


OUTPUT = ROOT / "build" / "memory-portability-final"
ROWS = {"allocations", "warnings", "ownership", "owner_stores", "boundaries",
        "borrow_origins", "indirect_calls"}


def matches(actual, expected):
    """Objects are partial matches. Lists are ordered subsequences of a single row."""
    if isinstance(expected, dict):
        return isinstance(actual, dict) and all(
            key in actual and matches(actual[key], value) for key, value in expected.items())
    if isinstance(expected, list):
        if not isinstance(actual, list):
            return False
        remaining = iter(actual)
        return all(any(matches(item, value) for item in remaining) for value in expected)
    return type(actual) is type(expected) and actual == expected


def review(snapshot, cases, root):
    if not cases or len({case["id"] for case in cases}) != len(cases):
        raise ValueError("Expectations need at least one case and unique case IDs")
    results = []
    for case in cases:
        file, proc, anchor = case["file"], case["proc"], case["anchor"]
        path = (root / file).resolve()
        if not anchor.strip() or not path.is_relative_to(root) or not case["checks"]:
            raise ValueError(f"Invalid source anchor or checks for {case['id']}")
        scopes = [s for s in snapshot["scopes"] if (s["file"], s["name"]) == (file, proc)]
        lines = path.read_text(encoding="utf-8-sig").splitlines() if path.is_file() else []
        locations = [n for s in scopes for n in range(s["first"], min(s["last"], len(lines)) + 1)
                     if anchor in lines[n - 1]]
        result = dict(id=case["id"], file=file, proc=proc, anchor=anchor, passed=False)
        results.append(result)
        if len(locations) != 1:
            result["error"] = f"Expected one indexed source anchor, found {len(locations)}"
            continue
        line, = locations
        result.update(line=line, source=lines[line - 1].strip(), checks=[], observed={})
        for check in case["checks"]:
            table = check["rows"]
            if table not in ROWS or not isinstance(check["where"], dict):
                raise ValueError(f"Invalid row selection in {case['id']}")
            if "count" in check and (type(check["count"]) is not int or check["count"] < 0):
                raise ValueError(f"Invalid count in {case['id']}")
            rows = [row for row in snapshot.get(table) or [] if
                    (row["site"]["file"], row["site"]["procedure"], row["site"]["line"]) == (file, proc, line)]
            result["observed"][table] = rows
            count = sum(matches(row, check["where"]) for row in rows)
            passed = count == check["count"] if "count" in check else count > 0
            assessment = dict(check, matched=count, passed=passed)
            if check.get("count") == 0:
                limits = snapshot["limits"]
                global_limit = any(limits.get(key) for key in ("overview", "conditions", "points", "reset_discovery"))
                local_limit = any((site["file"], site["procedure"], site["line"]) == (file, proc, line)
                                  for key in ("ordered_allocations", "limited_ownership_queries", "limited_reset_queries")
                                  for site in limits.get(key) or [])
                if count == 0 and (global_limit or local_limit):
                    assessment.update(passed=False, reason="Search limit prevents confirming absence")
            result["checks"].append(assessment)
        result["passed"] = all(check["passed"] for check in result["checks"])
    return results


def revision(root):
    def git(*args):
        result = subprocess.run(["git", "--no-optional-locks", "-C", str(root), *args],
                                capture_output=True, text=True)
        return result.stdout.strip() if result.returncode == 0 else None

    try:
        head = git("rev-parse", "HEAD")
        status = git("status", "--porcelain") if head else None
    except FileNotFoundError:
        head = status = None
    return {"head": head, "dirty": bool(status) if status is not None else None}


def verify(source, expectations, include_tests, revision_label=None):
    root = source.resolve(strict=True)
    if not root.is_dir():
        raise ValueError("The source root must be a directory")
    cases = json.loads(expectations.read_text(encoding="utf-8-sig"))
    procedures = sorted({case["proc"] for case in cases})
    mode = "include" if include_tests else "exclude"
    name = hashlib.sha256(f"{root}\0{expectations.resolve()}\0{mode}".encode()).hexdigest()[:12]
    with compiled_analyzer(OUTPUT) as (temp, compiler, analyze):
        snapshot = json.loads(analyze([str(root), mode, *procedures]))
        results = review(snapshot, cases, root)
        provenance = revision(root)
        if revision_label:
            provenance["source_label"] = revision_label
        report = dict(root=str(root), revision=provenance, target=snapshot["target"],
                      compiler=compiler, include_tests=include_tests, engine_fingerprint=engine_fingerprint(),
                      source_fingerprint=hashlib.sha256(json.dumps(snapshot["source_hashes"], sort_keys=True).encode()).hexdigest(),
                      catalogued_files=len(snapshot["source_hashes"]), active_scopes=len(snapshot["scopes"]),
                      budgets={k: v for k, v in snapshot.items() if k.endswith(("_limit", "_depth")) or k == "value_layers"},
                      limits=snapshot["limits"], review=results)
        destination = OUTPUT / f"{expectations.stem}-{name}.review.json"
        staged = temp / "review.json"
        staged.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        staged.replace(destination)
    print(destination)
    for row in results:
        print(f"{'PASS' if row['passed'] else 'FAIL'} {row['id']}  {row['file']}:{row.get('line', '?')}")
    if any(snapshot["limits"].values()):
        print("Analysis reached a limit. See the source sites and budgets in the report.")
    return int(not all(row["passed"] for row in results))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("expectations", type=Path)
    parser.add_argument("--include-tests", action="store_true")
    parser.add_argument("--revision", help="record a source revision or snapshot label alongside detected Git metadata")
    args = parser.parse_args()
    try:
        sys.exit(verify(args.source, args.expectations, args.include_tests, args.revision))
    except (KeyError, OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
