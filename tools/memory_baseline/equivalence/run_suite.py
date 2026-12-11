"""Headless, exact Memory differential gate. See docs/code/testing/memory-equivalence.md."""
import argparse
from collections import Counter
import gzip
import hashlib
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

from build import HERE, ROOT, build, fingerprint
from compare import coverage, digest, encode, differences, parse

sys.path.insert(0, str(HERE.parent))
import run as baseline

FIXTURES = ROOT / "tests/fixtures"
PIN = (HERE/"reference.txt").read_text().strip()
NESTED = {"memory_boundaries", "memory_dependency_flow", "memory_individual"}
GENERATED = {"depth_limit","parallel","edit_sequence"}


def checked(cmd, **kwargs):
    p = subprocess.run(cmd, capture_output=True, **kwargs)
    if p.returncode:
        raise RuntimeError(f"{Path(cmd[0]).name} exited {p.returncode}: "+p.stderr.decode("utf8","replace")[-3000:])
    return p.stdout


def reference_tree(dest, rev):
    oid = checked(["git","rev-parse","--verify","--end-of-options",rev+"^{commit}"], cwd=ROOT).decode().strip()
    archive = dest/"reference.zip"
    checked(["git","archive","--format=zip","-o",archive,oid,"src","tests/fixtures/memory_runtime"],cwd=ROOT)
    with zipfile.ZipFile(archive) as z:
        z.extractall(dest)
    return oid


def corpus(temp):
    fixtures = temp/"tests/fixtures"
    shutil.copytree(FIXTURES,fixtures,ignore=shutil.ignore_patterns(".odviser",".git","build"))
    shutil.copytree(ROOT/"src/tracking",temp/"src/tracking",ignore=shutil.ignore_patterns(".odviser"))
    for name in GENERATED:
        (fixtures/name).mkdir()
    code = "package depth\npass_0 :: proc(x:^int)->^int { return x }\n"
    for i in range(1,42):
        code += f"pass_{i} :: proc(x:^int)->^int {{ return pass_{i-1}(x) }}\n"
    code += "deep :: proc() { p:=new(int); q:=pass_41(p); free(q) }\n"
    (fixtures/"depth_limit/deep.odin").write_bytes(code.encode())
    for file in range(16):
        lines = ["package parallel"]
        for i in range(file*10,file*10+10):
            lines.append(f"task_{i} :: proc() {{ p:=new(int); p^={i}; free(p) }}")
        (fixtures/"parallel"/f"unit_{file:02}.odin").write_bytes(("\n".join(lines)+"\n").encode())
    (fixtures/"edit_sequence/entry.odin").write_bytes(b"package edit\nentry :: proc() { p:=make_value(); free(p) }\n")
    (fixtures/"edit_sequence/helper.odin").write_bytes(b"package edit\nmake_value :: proc()->^int { return new(int) }\n")
    return fixtures


def versions(src, name):
    yield "base"
    if name != "edit_sequence":
        return
    entry = src/"entry.odin"
    stamp = entry.stat()
    original = entry.read_bytes()
    entry.write_bytes(original.replace(b"free(p)",b"p^ = 42"))
    os.utime(entry,ns=(stamp.st_atime_ns,stamp.st_mtime_ns))
    yield "same_size_edit"
    extra = src/"additional.odin"
    extra.write_bytes(b"package edit\nadditional :: proc() { x:=make_value(); free(x) }\n")
    yield "added_caller"
    extra = extra.rename(src/"renamed.odin")
    yield "renamed"
    extra.unlink()
    entry.write_bytes(original)
    yield "reverted"


def save(path, value):
    data = encode(value).encode()
    path.write_bytes(gzip.compress(data, compresslevel=4, mtime=0))


def observe(exe, src, cache, phase, workers, seed, mode, include, roots, timeout):
    cache.mkdir(exist_ok=True)
    cmd = [exe,src,cache,"include" if include else "exclude",phase,str(workers),str(seed),mode]
    data = checked(cmd, cwd=exe.parent, timeout=timeout)
    snapshot, meta = parse(data, roots)
    if meta["hit"] != (phase == "cached") or (phase in ("cached","incremental") and not meta["indexed"]):
        raise ValueError(f"wrong reuse for {phase}: hit={meta['hit']} index files={meta['indexed']}")
    if phase == "fresh" and meta["indexed"]:
        raise ValueError("contaminated cold workspace")
    return snapshot, meta


def old_probe(folder, src, include, timeout):
    # Keep the original anchor oracle and selector instrumentation alongside
    # the app capture. Use this checkout's adapter with both engine revisions.
    dest = folder/"tools/memory_baseline"
    dest.mkdir(parents=True,exist_ok=True)
    exe = folder/("legacy.exe" if os.name=="nt" else "legacy")
    if not exe.exists():
        shutil.copyfile(HERE.parent/"main.odin",dest/"main.odin")
        checked(["odin","build",dest,"-o:minimal","-out:"+str(exe)],cwd=folder)
    snapshot = json.loads(checked([exe,src,"include" if include else "exclude","*"],cwd=folder,timeout=timeout))
    # selector_nodes is a map, never an ordered view. Preserve duplicate rows.
    snapshot["selectors"] = sorted(snapshot["selectors"] or [], key=encode)
    cases = json.loads((HERE.parent/"fixture.json").read_text(encoding="utf8"))
    anchors = baseline.review(snapshot,cases,src)
    return dict(snapshot=snapshot, review=anchors)


def compare_run(folder, label, ref, actual, meta):
    status = coverage(actual)
    expected = coverage(ref)
    row = dict(run=label,reference=digest(ref),observed=digest(actual),coverage=status,
               reference_coverage=expected,execution=meta)
    if row["reference"] != row["observed"]:
        row["status"]="DIFFERENT"
        save(folder/(label+".json.gz"),actual)
        path=folder/(label+".diff.jsonl")
        changes=Counter()
        with path.open("w",encoding="utf8") as out:
            for diff in differences(ref,actual):
                changes[diff["path"].split("/")[1]] += 1
                print(encode(diff),file=out)
        if not changes:
            raise ValueError("unequal snapshot hashes without field differences")
        row.update(diff=path.name,changes=dict(changes))
    elif status["limits"]:
        row["status"]="MATCH_LIMITED"
    elif status["uncertainty"]:
        row["status"]="MATCH_UNCERTAIN"
    else:
        row["status"]="MATCH"
    return row


def check_controls(name, version, snap, initial):
    if name=="depth_limit":
        if not any(p["stop"]=="Search_Limit" for p in snap["proofs"]) or not snap["analysis"][0]["order_limited"]:
            raise ValueError("depth fixture no longer reaches both production limits")
    if name=="parallel" and len(snap.get("allocations",[]))!=160:
        raise ValueError("parallel control missing analysis instances")
    if name=="memory_evidence" and not coverage(snap)["probes"].get("Search_Limit"):
        raise ValueError("one-unit evidence probe failed to hit its limit")
    if name=="memory_scope" and {v["view"][0]["kind"] for v in snap["views"]} != {"Project","Package","Entry","Subtree"}:
        raise ValueError("missing scope kind")
    if name=="edit_sequence":
        if version=="same_size_edit" and snap.get("warnings")==initial.get("warnings"):
            raise ValueError("mutation did not change the observed warnings")
        if version=="reverted" and digest(snap)!=digest(initial):
            raise ValueError("clean revert differs from original")


def suite(args, temp, output):
    fixtures=corpus(temp)
    known={p.name for p in fixtures.iterdir() if p.is_dir() and p.name.startswith(("memory_","allocator_","cleanup_"))} | GENERATED
    selected=set(args.case or known)
    if selected-known:
        raise ValueError(f"unknown fixtures: {sorted(selected-known)}")
    refroot=args.reference_root
    revision=None
    if not refroot:
        refroot=temp/"reference"
        refroot.mkdir()
        revision=reference_tree(refroot,args.reference_rev or PIN)
    binaries=[build(root,temp/label) for root,label in [(refroot,"before"),(args.candidate,"after")]]
    compiler=checked(["odin","version"]).decode().strip()
    odin=Path(checked(["odin","root"]).decode().strip())
    roots=[(str(path),label) for path,label in [(odin,"$ODIN"),(temp,"$CORPUS")] ]
    roots += [(p.replace("\\","/"),label) for p,label in roots]
    fixtures_hash = digest({p.relative_to(temp).as_posix():hashlib.sha256(p.read_bytes()).hexdigest()
                            for p in (temp/"tests").rglob("*.odin")})
    adapter = digest({p.name:hashlib.sha256(p.read_bytes()).hexdigest()
                      for p in HERE.iterdir() if p.name.endswith((".py",".odin.in"))})
    header=dict(format=1,fixture_tree=fixtures_hash,adapter=adapter,reference_revision=revision,reference=fingerprint(refroot),
                candidate=fingerprint(args.candidate),compiler=compiler,seed=args.seed,
                randomized_runs=args.randomized,worker_matrix=args.worker_matrix,fixtures=sorted(selected))
    (output/"manifest.json").write_text(json.dumps(header,indent=2)+"\n",encoding="utf8")
    totals=Counter()
    with (output/"results.jsonl").open("w",encoding="utf8") as results:
        for name in sorted(selected):
            src=fixtures/name
            if name in NESTED:
                src=src/"project"
            mode={"memory_scope":"scopes","memory_evidence":"budget"}.get(name,"normal")
            for include in ([False,True] if name=="memory_baseline" else [False]):
                initial=None
                rolling=temp/(name+"-rolling")
                for version in versions(src,name):
                    key=name+("-include" if include else "")+("-"+version if version!="base" else "")
                    folder=output/key
                    folder.mkdir()
                    try:
                        rng=random.Random(f"{args.seed}/{key}")
                        ref,meta=observe(binaries[0],src,temp/(key+"-ref"),"fresh",0,0,mode,include,roots,args.timeout)
                        check_controls(name,version,ref,initial)
                        if initial is None:
                            initial=ref
                        if name=="memory_baseline":
                            ref["legacy"]=[old_probe(binaries[0].parent,src,include,args.timeout)]
                        save(folder/"reference.json.gz",ref)
                        save(folder/"reference-execution.json.gz",meta)
                        cold=temp/(key+"-fresh")
                        plans=[("fresh",cold,"fresh",0,0),("cached",cold,"cached",0,0),
                               ("repeat",temp/(key+"-repeat"),"fresh",0,0),
                               ("serial",temp/(key+"-serial"),"fresh",1,0)]
                        for n in range(args.randomized):
                            plans.append((f"jitter-{n}",temp/f"{key}-jitter-{n}","fresh",
                                          rng.choice([2,3]),rng.randrange(1,2**30)))
                        for width in args.worker_matrix:
                            label=f"workers-{width}"
                            plans.append((label,temp/f"{key}-{label}","fresh",width,rng.randrange(1,2**30)))
                        if name=="edit_sequence":
                            plans += [("incremental",rolling,"fresh" if version=="base" else "incremental",3,123),
                                      ("reopened",rolling,"cached",1,0)]
                        # Keep reference instability distinct from candidate drift.
                        # Each execution is also compared to its own clean build.
                        plans.insert(0,("reference-repeat",temp/(key+"-replay"),"fresh",0,0))
                        candidate=None
                        for label,cache,phase,workers,seed in plans:
                            exe=binaries[int(label!="reference-repeat")]
                            snap,meta=observe(exe,src,cache,phase,workers,seed,mode,include,roots,args.timeout)
                            if name=="memory_baseline":
                                snap["legacy"]=[old_probe(exe.parent,src,include,args.timeout)]
                            row=compare_run(folder,label,ref,snap,meta)
                            if label=="fresh":
                                candidate=snap
                            elif candidate is not None and digest(candidate)!=row["observed"]:
                                row["candidate_drift"]=compare_run(folder,label+"-vs-fresh",candidate,snap,meta)["diff"]
                            row["case"]=key
                            totals[row["status"]]+=1
                            print(encode(row),file=results,flush=True)
                            if row["status"]=="DIFFERENT":
                                print(key,label,row["changes"],flush=True)
                        print(key, len(plans), "comparisons", coverage(ref), flush=True)
                    except (ValueError,RuntimeError,KeyError,IndexError,subprocess.TimeoutExpired,OSError) as exc:
                        totals["ERROR"]+=1
                        print(encode(dict(case=key,status="ERROR",error=str(exc))),file=results,flush=True)
                        print(key,"ERROR",exc,flush=True)
    print(output,dict(totals),flush=True)
    (output/"summary.json").write_text(json.dumps(totals,indent=2)+"\n",encoding="utf8")
    if totals["ERROR"]:
        return 3
    if totals["DIFFERENT"]:
        return 1
    if totals["MATCH_LIMITED"] and not args.allow_incomplete:
        return 2
    return 0


def main():
    p=argparse.ArgumentParser(description=__doc__)
    ref=p.add_mutually_exclusive_group()
    ref.add_argument("--reference-rev")
    ref.add_argument("--reference-root",type=Path)
    p.add_argument("--candidate",type=Path,default=ROOT)
    p.add_argument("--case",action="append")
    p.add_argument("--seed",type=int,default=20261208)
    p.add_argument("--randomized",type=int,default=2)
    p.add_argument("--worker-matrix", type=int, nargs="+", default=[])
    p.add_argument("--timeout",type=int,default=90)
    p.add_argument("--allow-incomplete",action="store_true")
    args=p.parse_args()
    if len(set(args.worker_matrix)) != len(args.worker_matrix) or any(w<1 for w in args.worker_matrix):
        p.error("worker counts must be positive and distinct")
    if args.timeout<1 or args.randomized<1:
        p.error("require positive timeout and at least one randomized run")
    output=ROOT/"build/memory-equivalence"/str(time.time_ns())
    output.mkdir(parents=True)
    print(output,flush=True)
    with tempfile.TemporaryDirectory(prefix="odviser-equivalence-") as folder:
        return suite(args,Path(folder),output)


if __name__=="__main__":
    sys.exit(main())

