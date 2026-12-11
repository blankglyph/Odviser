"""Weight observed replay masks by fresh, pre-link body timings on the edited inputs."""
import argparse
import json
from pathlib import Path
import tempfile

import body_coverage
import readiness
import rows


def weight(case, counts, lines):
    bodies = [line.split() for line in lines if line.startswith("BODY ")]
    hits, prefix = counts["body_replays"], counts["group_hits"]
    if len(bodies) != counts["body_walks"] + hits:
        raise ValueError((case, "body count differs", len(bodies), hits, counts["body_walks"]))
    # Group capture counts only actual walks, in catalog order. These paired
    # edits preserve that order. Independent corpora change only step_0.
    selected = bodies[:prefix]
    if hits > prefix:
        if case.isdecimal() and hits == len(bodies)-1 and prefix == 0:
            selected = bodies[1:]
        else:
            selected += [r for r in bodies[prefix:] if r[3] == "leaf"]
    if len(selected) != hits:
        raise ValueError((case, "unresolved replay mask", len(selected), hits))
    return dict(bodies=len(bodies), replayed=hits, prefix=prefix,
                walk_ns=sum(int(r[2]) for r in bodies), replay_weight_ns=sum(int(r[2]) for r in selected))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--pairs", type=Path, required=True)
    p.add_argument("--input-rev")
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    inputs = {}
    for line in args.pairs.read_text(encoding="utf8").splitlines():
        r = json.loads(line)
        if r.get("mode") == "resident" and "edited" in r:
            c = r["edited"]["counts"]
            keys = {k:c[k] for k in ("body_walks", "body_replays", "group_hits")}
            if inputs.setdefault(r["case"], (r["after"], keys)) != (r["after"], keys):
                raise ValueError("inconsistent replay counts")
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as d:
        rows.lock_file(lock)
        root = Path(d)
        source = readiness.input_sources(root, args.input_rev)
        exe = body_coverage.build(root)
        with args.output.open("x") as out:
            for case, (fp, counts) in inputs.items():
                with tempfile.TemporaryDirectory(dir=root) as tmp:
                    folder = Path(tmp)
                    target, _ = readiness.prepare(folder, case, source)
                    target.write_bytes((folder/"replacement").read_bytes())
                    assert rows.fingerprint(folder/"source") == fp
                    for trial in range(2):
                        run = rows.measure([exe, folder/"source"], folder, 150,
                                           min(5500*rows.MIB, int(rows.memory()[1]*.7)), 1700*rows.MIB)
                        if run["status"] != "ok":
                            raise RuntimeError((case, run))
                        result = weight(case, counts, (folder/"output.log").read_text().splitlines())
                        print(json.dumps(dict(case=case, trial=trial, source=fp, **result)), file=out, flush=True)
                        print(case, trial, result["replay_weight_ns"]/result["walk_ns"], flush=True)


if __name__ == "__main__":
    main()
