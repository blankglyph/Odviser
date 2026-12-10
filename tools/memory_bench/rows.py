"""Paired resident graph refresh, with one retired catalog per measurement."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

from datasets import snapshot
from monitor import MIB, measure, memory, WINDOWS
from run import BUILD, FLAGS, ROOT, compare_cache, fingerprint, generate, hardware, lock_file, output

HERE = Path(__file__).parent
CASES = {"scale": 100000, "early": 100000, "connected": 2000,
         "recursive": 2000, "aliases": 2000, "ui": 0, "engine": 0}


def build(folder, revision, check=False):
    if revision and revision != "clean":
        path = folder/"previous.zip"
        subprocess.run(["git","archive","--format=zip","-o",path,revision,"src"],check=True,cwd=ROOT)
        with zipfile.ZipFile(path) as archive:
            archive.extractall(folder)
    else:
        snapshot(ROOT/"src",folder/"src")
    driver = folder/"tools/rows"
    driver.mkdir(parents=True)
    code = (HERE/"rows.odin.in").read_text(encoding="utf8")
    if not revision:
        for key, replacement in {
            "IMAGES":"previous,current:^e.Memory_Row_Image",
            "INPUT":",previous_rows=previous,rows=current",
            "RELEASE":"if previous!=nil { e.memory_rows_destroy(previous) }",
            "STORE":"prior,rows:e.Memory_Row_Image; defer e.memory_rows_destroy(&rows)",
            "FIRST":",nil,&prior", "SECOND":",&prior,&rows",
        }.items():
            code = code.replace(f"/* {key} */",replacement)
    else:
        code = code.replace("work:string, /* IMAGES */", "work:string")
    if revision == "clean":
        # Each generation uses a fresh catalog and a normal index without
        # incremental cache inputs or resident rows. Keep validation and saving.
        code = code.replace(",cache_path=e.index_cache_path(work)", "")
        start = code.index("    if e.load_memory_cache(")
        end = code.index("    overview=e.memory_overview", start)
        code = code[:start] + "    idx=e.build_cleanup_index(&c)\n" + code[end:]
    (driver/"main.odin").write_text(code,encoding="utf8")
    exe = folder/("rows.exe" if WINDOWS else "rows")
    cmd = ["odin","check" if check else "build","tools/rows",*FLAGS]
    subprocess.run([x for x in cmd if not x.startswith('-o:')] if check else [*cmd,"-out:"+str(exe)],cwd=folder,check=True)
    return exe


def populate(folder, shape):
    source = folder/"source"
    source.mkdir()
    if CASES[shape]:
        generate(source, "scale" if shape=="early" else shape, CASES[shape])
        parts = sorted(source.glob("part_*.odin"))
        target = parts[0 if shape=="early" else -1]
        before,after = b"    defer free(p)", b"    p^ = n       "
    else:
        snapshot(ROOT/"src"/shape,source)
        if shape=="ui":
            target = source/"context.odin"
            before,after = b"make([dynamic]Id)",b"make([dynamic]Id, 0, 8)"
        else:
            target = source/"memory_leaf.odin"
            before,after = b"depth>16",b"depth>17"
    original = target.read_bytes()
    changed = original.replace(before,after,1)
    assert original!=changed
    (folder/"replacement").write_bytes(changed)
    return target,original


def run(exe, folder, target, original):
    target.write_bytes(original)
    work = folder/"work"
    work.mkdir()
    cap = min(6144*MIB, int(memory()[1]*0.72))
    if cap<512*MIB or shutil.disk_usage(folder).free<2*1024*MIB:
        raise RuntimeError("insufficient headroom")
    observation = measure([exe,target.name],folder,240,cap,1700*MIB)
    lines = (folder/"output.log").read_text(errors="replace").splitlines()
    if observation["status"]!="ok":
        raise RuntimeError(f"{observation}: {str(lines[-2:])[-350:]}")
    reports = [json.loads(x.split(" ",1)[1]) for x in lines if x.startswith("ODVISER_BENCH ")]
    published = [int(x.split()[1]) for x in lines if x.startswith("PUBLISHED ")]
    assert len(reports)==len(published)==2
    for r in reports:
        assert not r["errors"] and r["counts"]["memory_saves"] and not r["cache_hit"]
    observation.update(initial=reports[0],edited=reports[1],published_ns=published,
                       cache_bytes=sum(p.stat().st_size for p in work.rglob("*.bin")))
    return observation


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--reference",default="e5676a2",help="Git revision or clean for current code without any replay")
    p.add_argument("--repeat",type=int,default=3)
    p.add_argument("--cases",nargs="+",choices=CASES,default=list(CASES)[:-1])
    p.add_argument("--output",type=Path,required=True)
    args = p.parse_args()
    if args.repeat<1:
        p.error("positive repeat required")
    BUILD.mkdir(exist_ok=True,parents=True)
    ref = "clean" if args.reference == "clean" else output("git","rev-parse","--verify","--end-of-options",args.reference+"^{commit}")
    differences = []
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory(prefix="odviser-rows-") as tmp:
        lock_file(lock)
        root = Path(tmp)
        binaries = {}
        for label,revision in [("previous",ref),("candidate",None)]:
            sub = root/label
            sub.mkdir()
            binaries[label]=build(sub,revision)
        with args.output.open("x") as log:
            print(json.dumps(dict(reference=ref,flags=FLAGS,hardware=hardware(),candidate=fingerprint(ROOT/"src"),
                                  binaries={k:hashlib.sha256(v.read_bytes()).hexdigest() for k,v in binaries.items()})),file=log)
            for shape in args.cases:
                for rep in range(args.repeat):
                    with tempfile.TemporaryDirectory(dir=root) as folder:
                        folder=Path(folder)
                        target,original=populate(folder,shape)
                        dataset=fingerprint(folder/"source")
                        pair=[]
                        for label in list(binaries)[::1 if rep%2==0 else -1]:
                            row=run(binaries[label],folder,target,original)
                            (folder/"work").rename(folder/label)
                            row.update(shape=shape,repeat=rep,variant=label,dataset=dataset,after=fingerprint(folder/"source"))
                            print(json.dumps(row,separators=(",",":")),file=log,flush=True)
                            pair.append(row)
                            print(shape,rep,label,round(row["published_ns"][1]/1e6),flush=True)
                        assert pair[0]["after"]==pair[1]["after"]
                        for key in ("initial","edited"):
                            drift=compare_cache(pair[0][key],pair[1][key])
                            if drift:
                                differences.append(f"{shape} pair {rep} {key} drift: {drift}")
                                print(differences[-1], flush=True)
    if differences:
        raise RuntimeError("\n".join(differences))


if __name__=="__main__":
    main()
