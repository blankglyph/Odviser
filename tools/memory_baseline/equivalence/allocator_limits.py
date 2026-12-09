"""Force follow-up exhaustion only in disposable reference and candidate builds."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from build import HERE, ROOT, patch
from run_suite import PIN, reference_tree


def main():
    with tempfile.TemporaryDirectory(prefix="odviser-followup-") as td:
        reference, candidate = Path(td)/"ref", Path(td)/"candidate"
        reference.mkdir()
        reference_tree(reference, PIN)
        for part in ("src", "tests/fixtures/memory_runtime"):
            shutil.copytree(ROOT/part, candidate/part)
        overview = reference/"src/engine/memory_overview.odin"
        for key in ("relevant=strict_relevant", "relevant=to_result"):
            suffix = key+",observations=observed})"
            patch(overview, suffix, suffix[:-1]+",work_limit=1)")
        worker = "src/engine/memory_parallel_searches.odin"
        for key in ("strict_relevant", "to_result"):
            suffix = "relevant=inputs."+key+",observations=inputs.observed})"
            patch(reference/worker, suffix, suffix[:-1]+",work_limit=1)")
        for name in ("Values", "Strict"):
            marker = "profile=."+name
            patch(candidate/worker, marker, "work_limit=1,"+marker)
        # Exercise the packed projection on the small controls too.
        patch(candidate/"src/engine/memory_allocator_plan.odin",
              "ODVISER_VERIFY_ALLOCATOR_PLAN,false", "ODVISER_VERIFY_ALLOCATOR_PLAN,true")
        patch(candidate/"src/engine/memory_overview.odin", "    extra:=memory_run_searches",
              "    assert(first_limit<len(groups) && len(deferred)>0)\n    extra:=memory_run_searches")
        run = subprocess.run([sys.executable, HERE/"run_suite.py", "--reference-root", reference,
                              "--candidate", candidate, "--case", "allocator_followup"],
                             cwd=ROOT, capture_output=True, text=True)
        print(run.stdout, end="")
        if run.returncode != 2:
            raise SystemExit("Expected explicitly limited equivalence. "+run.stderr[-1500:])
        out = Path(run.stdout.splitlines()[0])
        rows = [json.loads(line) for line in (out/"results.jsonl").read_text().splitlines()]
        if not rows or any(r["status"]!="MATCH_LIMITED" or r.get("candidate_drift") for r in rows):
            raise SystemExit("missing partial-analysis comparison or drift")


if __name__ == "__main__":
    main()
