"""Compare each diagnostic switch with a separate, uninstrumented clean process."""
from collections import Counter
from contextlib import ExitStack
from pathlib import Path
import random
import shutil
import sys
import tempfile
import time

from row_stage import instrument

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"memory_baseline"/"equivalence"))
from build import ROOT, build, patch
from edits import changes, rolling_capture
from run_suite import checked, compare_run, encode, parse, save

MODES = ("plain","resident","repack","streamless","loose","walk")


def main():
    out = ROOT/"build"/"memory-equivalence"/f"row-study-{time.time_ns()}"
    out.mkdir(parents=True)
    print(out,flush=True)
    rng = random.Random(20261210)
    totals = Counter()
    sharing = Counter()
    with tempfile.TemporaryDirectory(prefix="odviser-row-gate-") as tmp, (out/"results.jsonl").open("w") as log:
        root = Path(tmp)
        src = root/"project"
        src.mkdir()
        base = build(ROOT,root/"ordinary")
        study = root/"study"
        shutil.copytree(ROOT/"src",study/"src")
        fixture = "tests/fixtures/memory_runtime"
        shutil.copytree(ROOT/fixture,study/fixture)
        engine = study/"src"/"engine"
        instrument(engine)
        patch(engine/"cleanup_review.odin","if rows!=nil {\n        scope:=",
              'row_switch()\n    if rows!=nil && variant!="plain" && variant!="walk" {\n        scope:=')
        (engine/"row_switch.odin").write_text('''package engine
import "core:os"
import "core:path/filepath"
row_switch :: proc() { variant=filepath.base(os.args[2]) }
''',encoding="utf8")
        exe = build(study,root/"candidate")
        roots = [(checked(["odin","root"]).decode().strip(),"$ODIN"),(str(root),"$CORPUS")]
        roots += [(p.replace("\\","/"),t) for p,t in roots]
        with ExitStack() as stack:
            requests = {}
            for mode in MODES:
                work = root/mode
                work.mkdir()
                requests[mode] = stack.enter_context(rolling_capture(exe,src,work,roots))
            for step,label in enumerate(changes(src,rng,1)):
                work = root/f"clean-{step}"
                work.mkdir()
                ref,baseline = parse(checked([base,src,work,"exclude","clean","1","0","scopes"],
                                             cwd=base.parent,timeout=90),roots)
                if baseline["hit"] or baseline["reused"] or baseline["indexed"]:
                    raise RuntimeError("Contaminated control")
                for mode,request in requests.items():
                    actual,meta = request(rng.choice([1,2,4,8]),rng.randrange(1,2**30))
                    key = f"{step}-{label}-{mode}"
                    row = compare_run(out,key,ref,actual,meta)
                    print(encode(row),file=log,flush=True)
                    if row["status"]=="DIFFERENT":
                        save(out/(key+"-clean.json.gz"),ref)
                        raise RuntimeError(key)
                    if meta["hit"]!=(label in ("unchanged","trailing_comment")):
                        raise RuntimeError("Unexpected cache behavior "+key)
                    if step>1 and not meta["hit"]:
                        if bool(meta["replayed"])!=(mode!="walk"):
                            raise RuntimeError("Replay switch "+key)
                        # Compaction may legitimately copy every surviving row for one edit.
                        sharing[mode]+=meta["forward_rows"]+meta["backward_rows"]
                        if (sharing[mode] or meta["link_hits"]) and mode in ("walk","plain","repack"):
                            raise RuntimeError("Sharing switch "+key)
                    totals[mode,row["status"]]+=1
                print(step,label,flush=True)
    if not all(sharing[m] for m in ("resident","streamless","loose")):
        raise RuntimeError(sharing)
    print(sharing,totals)


if __name__=="__main__":
    main()
