"""Exact disk-stream comparison. A clean app and the resident app never run together."""
import argparse
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time

from build import ROOT, build
from graph import compare_graph

sys.path.insert(0, str(ROOT/"tools/memory_bench"))
from monitor import MIB, memory, sample
from datasets import fingerprint


def observe(proc, path, start, rolling, timeout):
    deadline = time.monotonic()+timeout
    peak = 0
    next_progress = time.monotonic()+60
    marker = b"generation-end\n" if rolling else b'finished {"ok":true}\n'
    with path.open("rb") as reader:
        while True:
            done = proc.poll() is not None
            if not done:
                peak = max(peak, *sample(proc)[1:])
            end = reader.seek(0, 2)
            reader.seek(max(start,end-128))
            tail = reader.read(end-reader.tell()).replace(b"\r\n", b"\n")
            if done and proc.returncode:
                raise RuntimeError((path.name, proc.returncode, tail))
            if end > start and tail.endswith(marker) and (rolling or done):
                break
            now = time.monotonic()
            if now>=next_progress:
                print(path.parent.name, "capture in progress", end-start, "bytes,", peak//MIB, "MiB peak", flush=True)
                next_progress = now+60
            available = memory()[1]
            disk = shutil.disk_usage(path.parent).free
            cause = ("missing completion" if done else "timeout" if time.monotonic()>deadline else
                     "memory guard" if available<1600*MIB else "disk guard" if disk<3*1024*MIB else "")
            if cause:
                raise RuntimeError((cause,path.name,peak,end,available,disk,tail))
            time.sleep(.05)
        reader.seek(start)
        first = reader.readline(16384)
        if not first.startswith(b"execution "):
            raise ValueError(first[:120])
        meta = json.loads(first.split(b" ",1)[1])
        lo = reader.tell()
        reader.seek(max(lo,end-128))
        tail = reader.read(end-reader.tell())
        hi = end
        if rolling:
            hi -= len(tail)-tail.rindex(b"generation-end")
        if not tail[:len(tail)-(end-hi)].replace(b"\r\n",b"\n").endswith(b'finished {"ok":true}\n'):
            raise ValueError("incomplete observation stream")
        return end, lo, hi, meta, peak


def equal_stream(ref, a, candidate, b):
    # Both processes see the exact same source root. Map keys are sorted
    # in the adapter. Every other byte including the site dictionary counts.
    with ref.open("rb") as left, candidate.open("rb") as right:
        left.seek(a[1])
        right.seek(b[1])
        pos = 0
        while True:
            x = left.read(min(1<<20,a[2]-left.tell()))
            y = right.read(min(1<<20,b[2]-right.tell()))
            if x != y:
                j = next((i for i,(l,r) in enumerate(zip(x,y)) if l!=r), min(len(x),len(y)))
                raise ValueError(("semantic difference",pos+j,x[max(0,j-64):j+96],y[max(0,j-64):j+96]))
            if not x:
                return pos
            pos += len(x)


def run(exe, folder, case, timeout, scope, out):
    import connected
    target, original = connected.prepare(folder,case,ROOT/"src/engine")
    source = folder/"source"
    changed = (folder/"replacement").read_bytes()
    if original == changed:
        raise ValueError("empty mutation")
    refs = []
    for i, data in enumerate((original,changed)):
        target.write_bytes(data)
        work = folder/f"clean{i}"
        work.mkdir()
        path = work/"semantic"
        with path.open("wb") as stdout:
            proc = subprocess.Popen([exe,source,work,"exclude","clean","1","0",scope],
                                    cwd=exe.parent,stdout=stdout)
            try:
                info = observe(proc,path,0,False,timeout)
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.wait()
        if any(info[3][k] for k in ("hit","indexed","reused","group_hits","replayed")):
            raise ValueError("contaminated clean analysis")
        refs.append((work,path,info,fingerprint(source)))
        print(case, "clean", i, info[2]-info[1], flush=True)
    work = folder/"rolling"
    work.mkdir()
    path = work/"semantic"
    with path.open("wb") as stdout:
        proc = subprocess.Popen([exe,source,work,"exclude","edit","0","0",scope],
                                cwd=exe.parent,stdin=subprocess.PIPE,stdout=stdout)
        start = 0
        try:
            for step,(phase,workers) in enumerate((("fresh",2),("warm",4),("edit",8),("restored",1))):
                i = step//2
                if step%2 == 0:
                    target.write_bytes((original,changed)[i])
                clean,ref,baseline,fp = refs[i]
                if fingerprint(source)!=fp:
                    raise ValueError("source drift")
                proc.stdin.write(struct.pack("<II",workers,173+step))
                proc.stdin.flush()
                result = observe(proc,path,start,True,timeout)
                start = result[0]
                meta = result[3]
                if meta["hit"] != bool(step%2):
                    raise ValueError((phase,meta))
                graph = compare_graph(clean,work,phase,check_reverse=step%2 == 0)
                state_bytes = 0
                if scope=="state":
                    with (clean/"state.bin").open("rb") as a,(work/"state.bin").open("rb") as b:
                        last = b""
                        while True:
                            x,y = a.read(1<<20),b.read(1<<20)
                            if x!=y:
                                j = next((i for i,(l,r) in enumerate(zip(x,y)) if l!=r), min(len(x),len(y)))
                                pos = state_bytes+j
                                def field(folder):
                                    lines=(folder/"state.fields").read_text().splitlines()
                                    return next((row for row in lines if int(row.split()[0])>pos),"EOF")
                                raise ValueError(("persisted state difference",pos,field(clean),field(work),x[j:j+16].hex(),y[j:j+16].hex()))
                            if not x:
                                if not last.endswith(b"state-end"):
                                    raise ValueError("incomplete index/overview capture")
                                break
                            last = last[-9:]+x[-9:]
                            state_bytes += len(x)
                semantic = equal_stream(ref,baseline,path,result)
                print(json.dumps(dict(case=case,phase=phase,scope=scope,source=fp,graph_bytes=graph,
                                      semantic_bytes=semantic,state_bytes=state_bytes,peak=result[4],execution=meta,
                                      status="MATCH_COVERAGE_NOT_INFERRED")),file=out,flush=True)
                print(case,phase,graph,semantic,meta["group_hits"],flush=True)
        finally:
            proc.stdin.close()
            try:
                proc.wait(10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        if proc.returncode:
            raise RuntimeError(("retirement failed",proc.returncode))


def main():
    import connected
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cases",nargs="+",choices=connected.CASES,required=True)
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--timeout",type=int,default=480)
    p.add_argument("--scopes",action="store_true")
    p.add_argument("--state",action="store_true",help="Compare all persisted logical fields instead of enumerating UI queries")
    args = p.parse_args()
    if args.scopes and args.state:
        p.error("--state and --scopes are separate comparisons")
    os.environ["ODVISER_MEMORY_CONNECTED"]="1"
    for key in ("ODVISER_MEMORY_GROUPS","ODVISER_VERIFY_GROUPS","ODVISER_VERIFY_CONNECTED"):
        os.environ.pop(key,None)
    with tempfile.TemporaryDirectory() as tmp,args.output.open("x") as log:
        exe = build(ROOT,Path(tmp)/"candidate",graph=True,release=True,state=args.state)
        for case in args.cases:
            with tempfile.TemporaryDirectory(dir=tmp) as d:
                try:
                    run(exe,Path(d),case,args.timeout,"state" if args.state else "scopes" if args.scopes else "normal",log)
                except (RuntimeError, ValueError, OSError) as error:
                    print(json.dumps(dict(case=case,status="FAILED",error=str(error))),file=log,flush=True)
                    raise


if __name__=="__main__":
    main()
