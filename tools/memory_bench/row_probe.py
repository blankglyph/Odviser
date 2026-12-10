"""Isolated 18B.1 experiments. Always compare the same source and analyzer revision."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

from rows import (BUILD, CASES, FLAGS, MIB, ROOT, compare_cache, fingerprint, hardware,
                  lock_file, measure, memory, populate)
from row_stage import stage

MODES = ("plain","resident","repack","streamless","loose","walk")
PHASES = ("initial","edit","restore")


def capture(exe, root, variant, target, original):
    target.write_bytes(original)
    work = root/"work"
    work.mkdir()
    limit = min(6144*MIB, int(memory()[1]*0.76))
    if limit < 512*MIB or shutil.disk_usage(root).free < 2*1024*MIB:
        raise RuntimeError("Insufficient resource headroom")
    stats = measure([exe,target.name,variant],root,360,limit,1600*MIB)
    lines = (root/"output.log").read_text(errors="replace").splitlines()
    if stats["status"]!="ok":
        raise RuntimeError((stats,str(lines[-2:])[-400:]))
    reports = [json.loads(x[14:]) for x in lines if x.startswith("ODVISER_BENCH ")]
    details = [json.loads(x[5:]) for x in lines if x.startswith("DIAG ")]
    times = [int(x.split()[1]) for x in lines if x.startswith("PUBLISHED ")]
    if not len(details)==len(reports)==len(times)==3:
        raise RuntimeError("Incomplete capture")
    stats["cache_bytes"] = sum(p.stat().st_size for p in work.rglob("*.bin"))
    for k,r,d,t in zip(PHASES,reports,details,times):
        if r["errors"] or r["cache_hit"]!=(k=="restore") or (k!="restore" and not r["counts"]["memory_saves"]):
            raise RuntimeError(f"Unexpected cache or analysis result in {k}")
        r.pop("searches",None)
        stats[k] = dict(r,diag=d,published_ns=t)
    return stats


def run(exe, out, cases, variants, repeat):
    header = dict(hardware=hardware(),flags=FLAGS,source=fingerprint(ROOT/"src"/"engine"),
                  binary=hashlib.sha256(exe.read_bytes()).hexdigest())
    print(json.dumps(header), file=out, flush=True)
    drift = []
    for shape in cases:
        baseline = None
        for i in range(repeat):
            with tempfile.TemporaryDirectory(prefix="odviser-row-study-") as temp:
                root = Path(temp)
                target,original = populate(root,shape)
                before = fingerprint(root/"source")
                for mode in variants[::1 if i%2==0 else -1]:
                    result = capture(exe,root,mode,target,original)
                    (root/"work").rename(root/mode)
                    result.update(shape=shape,variant=mode,repeat=i,before=before,after=fingerprint(root/"source"))
                    baseline = baseline or result
                    if any(baseline[k]!=result[k] for k in ("before","after")):
                        raise RuntimeError("Source drift")
                    for k in PHASES:
                        diff = compare_cache(baseline["edit" if k=="restore" else k],result[k])
                        if diff:
                            drift.append((shape,i,mode,k,diff))
                    print(json.dumps(result,separators=(",",":")),file=out,flush=True)
                    print(shape,i,mode,*[round(result[k]["published_ns"]/1e6) for k in PHASES],flush=True)
    if drift:
        raise RuntimeError(drift)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cases",choices=CASES,nargs="+",default=["ui","scale","connected"])
    parser.add_argument("--modes",choices=MODES,nargs="+",default=list(MODES))
    parser.add_argument("--repeat",type=int,default=3)
    parser.add_argument("--output",required=True,type=Path)
    parser.add_argument("--exe",type=Path,help="Reuse an already staged local release probe")
    args = parser.parse_args()
    if args.repeat<1 or len(set(args.modes))!=len(args.modes):
        parser.error("Use positive repeats and distinct modes")
    BUILD.mkdir(parents=True,exist_ok=True)
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        exe = args.exe.resolve() if args.exe else stage(Path(tmp))
        with args.output.open("x") as log:
            run(exe,log,args.cases,args.modes,args.repeat)


if __name__=="__main__":
    main()
