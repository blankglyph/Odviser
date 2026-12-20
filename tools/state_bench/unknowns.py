"""Rank local gaps by distinct unknown inputs and audit label changes on fixed source."""
import argparse
from collections import Counter
from pathlib import Path


def parse(text):
    """Use the full declaration location, procedure, slot and name as the identity."""
    lines = text.splitlines()
    if not lines or not lines[0].startswith("formals="):
        raise ValueError("Expected a --parameters report")
    header = dict(field.split("=", 1) for field in lines[0].split())
    entries = {}
    for line in lines[1:]:
        if not line.startswith("  "):
            key, label = line.rsplit(" ", 1)
            if key in entries or label not in {"Direct", "Indirect", "Unknown", "Read_Only"}:
                raise ValueError(f"Invalid or duplicate parameter: {line}")
            reasons = set()
            entries[key] = label, reasons
        elif " unknown=" in line:
            reasons.add(line.split(" unknown=")[1].split()[0])
    counts = Counter(label for label, _ in entries.values())
    if len(entries) != int(header["formals"]) or any(
            counts[label] != int(header[label.lower()]) for label in ("Direct", "Indirect", "Unknown", "Read_Only")):
        raise ValueError("Incomplete --parameters report")
    return entries


def rank(entries):
    affected, sole = Counter(), Counter()
    propagated = 0
    for label, reasons in entries.values():
        if label != "Unknown":
            continue
        affected.update(reasons)
        if len(reasons) == 1:
            sole.update(reasons)
        elif not reasons:
            propagated += 1
    return affected, sole, propagated


def changes(before, after):
    if before.keys() != after.keys():
        raise ValueError("Parameter identities changed. Compare reports on the same snapshot and scope.")
    return [(key, old, after[key][0]) for key, (old, _) in before.items() if old != after[key][0]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--before", type=Path, help="previous --parameters report on identical input")
    args = parser.parse_args()
    current = parse(args.report.read_text(encoding="utf-8"))
    affected, sole, propagated = rank(current)
    print("Reason        Unknown inputs  Sole local reason")
    for reason in sorted(affected, key=lambda r: (-affected[r], r)):
        print(f"{reason:<14}{affected[reason]:>14}{sole[reason]:>19}")
    print(f"Propagated only {propagated}")
    if args.before:
        old = parse(args.before.read_text(encoding="utf-8"))
        delta = changes(old, current)
        for (a, b), count in sorted(Counter((a, b) for _, a, b in delta).items()):
            print(f"{a} -> {b} {count}")
        for key, a, b in delta:
            if b == "Read_Only":
                print(f"Review {a} -> {b} {key}")


if __name__ == "__main__":
    main()
