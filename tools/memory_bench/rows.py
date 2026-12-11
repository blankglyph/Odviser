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


def stage_sources(folder, revision):
    if revision and revision != "clean":
        path = folder/"previous.zip"
        subprocess.run(["git","archive","--format=zip","-o",path,revision,"src"],check=True,cwd=ROOT)
        with zipfile.ZipFile(path) as archive:
            archive.extractall(folder)
    else:
        snapshot(ROOT/"src",folder/"src")


def build(folder, revision, check=False, groups=None, resident=True, probe=False, identity=False, verify_graph=False, contributions=None, graph_only=False, history=False, engine_source=None):
    if engine_source is not None and revision in (None, "clean"):
        snapshot(engine_source, folder/"src")
    else:
        stage_sources(folder, revision)
    driver = folder/"tools/rows"
    driver.mkdir(parents=True)
    code = (HERE/"rows.odin.in").read_text(encoding="utf8")
    if (not revision or identity) and resident:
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
    if identity:
        scan = (HERE/"row_scan.odin.in").read_text(encoding="utf8")
        if not (folder/"src/engine/memory_identity.odin").exists():
            scan = scan.replace("in row.arcs", "in row").replace("e.cleanup_bound(row,arc)", "e.cleanup_expand(arc)")
        code = code.replace("false,first,ready,&arena)", "false,first,ready,&arena)\n    scan(&idx)") + "\n" + scan
    if graph_only:
        # Private graph probe only. No incomplete overview may enter a cache.
        assert identity and not verify_graph and not probe and not revision
        for line in ("    overview=e.memory_overview(&idx,&c)",
                     "    if !e.save_memory_cache(path,key,&idx,&overview) { os.exit(5) }"):
            if code.count(line)!=1:
                raise ValueError("review graph probe staging")
            code=code.replace(line,"")
    if verify_graph:
        code = code.replace("    scan(&idx)", "    scan(&idx)\n    verify_graph(root,&idx)")
        code += "\n" + (HERE/"row_compare.odin.in").read_text(encoding="utf8")
    if probe:
        # This path exists only in the private benchmark tree. An incomplete
        # index is never presented as an overview or stored in an app cache.
        source = folder/"src/engine/cleanup_review.odin"
        text = source.read_text(encoding="utf8")
        mark = "    bench_lap(.procedures,&phase_clock)"
        assert text.count(mark)==1
        source.write_text(text.replace(mark,mark+"\n    if probe_bodies { return idx }")+
                          "\nprobe_bodies:bool\n",encoding="utf8")
        code = code.replace('    root,work:=', '    e.probe_bodies=len(os.args)>2\n    root,work:=')
        code = code.replace('    overview=e.memory_overview(&idx,&c)',
                            '    if !e.probe_bodies { overview=e.memory_overview(&idx,&c) }')
    if revision == "clean":
        # Each generation uses a fresh catalog and a normal index without
        # incremental cache inputs or resident rows. Keep validation and saving.
        code = code.replace(",cache_path=e.index_cache_path(work)", "")
        start = code.index("    if e.load_memory_cache(")
        end = code.index("    overview=e.memory_overview", start)
        code = code[:start] + "    idx=e.build_cleanup_index(&c)\n" + code[end:]
    if history:
        # The rolling editor publishes an empty row image on a cache hit.
        # Keep the clean control independently rebuilding every generation.
        assert identity and not (probe or verify_graph or graph_only)
        code = code[:code.index("main :: proc()")]
        if revision != "clean":
            begin = code.index("    if e.load_memory_cache(")
            end = code.index("    if e.count_changed_sources", begin)
            lookup = code[begin:code.index(" {\n", begin)].replace("    if ", "    hit:=", 1)
            analysis = code[code.index("    idx=e.build_cleanup_index", begin):end]
            code = code[:begin] + lookup + "\n    if !hit {\n" + analysis + "    }\n" + code[end:]
        else:
            code = code.replace("    idx=e.build_cleanup_index(&c)", "    hit:=false\n    idx=e.build_cleanup_index(&c)")
        code = code.replace("if !e.save_memory_cache", "if !hit && !e.save_memory_cache")
        code = code.replace("&overview,false,first,ready", "&overview,hit,first,ready")
        main = (HERE/"readiness_history.odin.in").read_text(encoding="utf8")
        if resident:
            main = main.replace("/* ROWS */", "images:[2]e.Memory_Row_Image; defer { for &image in images { e.memory_rows_destroy(&image) } }")
            main = main.replace("/* NEXT */", ", &images[(epoch+1)%2], &images[epoch%2]")
        code += main + "\n" + scan
    (driver/"main.odin").write_text(code,encoding="utf8")
    exe = folder/("rows.exe" if WINDOWS else "rows")
    cmd = ["odin","check" if check else "build","tools/rows",*FLAGS]
    if contributions is not None:
        cmd.append("-define:ODVISER_MEMORY_CONTRIBUTIONS="+str(contributions).lower())
    if groups:
        cmd.append(f"-define:ODVISER_{groups}_GROUPS=true")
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


def run(exe, folder, target, original, prelink=False, graph_only=False):
    target.write_bytes(original)
    work = folder/"work"
    work.mkdir()
    cap = min(6144*MIB, int(memory()[1]*0.72))
    if cap<512*MIB or shutil.disk_usage(folder).free<2*1024*MIB:
        raise RuntimeError("insufficient headroom")
    relative = target.relative_to(folder/"source")
    observation = measure([exe,str(relative)]+(["prelink"] if prelink else []),folder,240,cap,1700*MIB)
    lines = (folder/"output.log").read_text(errors="replace").splitlines()
    if observation["status"]!="ok":
        raise RuntimeError(f"{observation}: {str(lines[-2:])[-350:]}")
    reports = [json.loads(x.split(" ",1)[1]) for x in lines if x.startswith("ODVISER_BENCH ")]
    published = [int(x.split()[1]) for x in lines if x.startswith("PUBLISHED ")]
    assert len(reports)==len(published)==2
    for r in reports:
        assert not r["errors"] and bool(r["counts"]["memory_saves"]) == (not graph_only) and not r["cache_hit"]
    scans = [list(map(int,x.split()[1:])) for x in lines if x.startswith("ROW_SCAN ")]
    if scans:
        assert len(scans)==2
        observation["scans"]=scans
    for label in ("RETIRE","ARENA_DROP"):
        observation[label.lower()+"_ns"] = [int(x.split()[1]) for x in lines if x.startswith(label+" ")]
    observation.update(initial=reports[0],edited=reports[1],published_ns=published,
                       cache_bytes=sum(p.stat().st_size for p in work.rglob("*.bin")))
    return observation


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--reference",default="e5676a2",help="Git revision or clean for current code without any replay")
    p.add_argument("--repeat",type=int,default=3)
    p.add_argument("--cases",nargs="+",choices=CASES,default=list(CASES)[:-1])
    p.add_argument("--probe",action="store_true",help="Include separately labelled pre-link pairs before the full engine run")
    p.add_argument("--plain",action="store_true",help="Compare group modes with resident row images disabled, as in ordinary release builds")
    p.add_argument("--groups",choices=["VERIFY","MEMORY"],help="Compare the same working tree with group replay disabled and verification or replay enabled")
    p.add_argument("--output",type=Path,required=True)
    args = p.parse_args()
    if args.probe and not args.plain:
        p.error("--probe requires --plain")
    if args.plain and not args.groups:
        p.error("--plain requires --groups")
    if args.repeat<1:
        p.error("positive repeat required")
    BUILD.mkdir(exist_ok=True,parents=True)
    ref = None
    if not args.groups:
        ref = "clean" if args.reference == "clean" else output("git","rev-parse","--verify","--end-of-options",args.reference+"^{commit}")
    differences = []
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory(prefix="odviser-rows-") as tmp:
        lock_file(lock)
        root = Path(tmp)
        binaries = {}
        for label,revision in [("previous",ref),("candidate",None)]:
            sub = root/label
            sub.mkdir()
            binaries[label]=build(sub,revision,groups=args.groups if label=="candidate" else None,resident=not args.plain,probe=args.probe)
        with args.output.open("x") as log:
            print(json.dumps(dict(reference=ref,groups=args.groups,resident=not args.plain,flags=FLAGS,hardware=hardware(),candidate=fingerprint(ROOT/"src"),
                                  binaries={k:hashlib.sha256(v.read_bytes()).hexdigest() for k,v in binaries.items()})),file=log)
            plans = [(s,False) for s in args.cases]
            if args.probe:
                plans = [(s,True) for s in args.cases]+plans
            for shape,prelink in plans:
                for rep in range(args.repeat):
                    with tempfile.TemporaryDirectory(dir=root) as folder:
                        folder=Path(folder)
                        target,original=populate(folder,shape)
                        dataset=fingerprint(folder/"source")
                        pair=[]
                        for label in list(binaries)[::1 if rep%2==0 else -1]:
                            row=run(binaries[label],folder,target,original,prelink=prelink)
                            (folder/"work").rename(folder/label)
                            row.update(shape=shape,prelink=prelink,repeat=rep,variant=label,dataset=dataset,after=fingerprint(folder/"source"))
                            print(json.dumps(row,separators=(",",":")),file=log,flush=True)
                            pair.append(row)
                            print("prelink" if prelink else "full",shape,rep,label,round(row["published_ns"][1]/1e6),flush=True)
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
