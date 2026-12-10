"""Bounded, single-thread storage experiment with a trusted synthetic change mask."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

from rows import BUILD, MIB, WINDOWS, hardware, lock_file, measure, memory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",required=True,type=Path)
    args = parser.parse_args()
    BUILD.mkdir(exist_ok=True,parents=True)
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        root = Path(tmp)
        code = Path(__file__).with_name("row_blocks.odin.in").read_bytes()
        (root/"main.odin").write_bytes(code)
        exe = root/("blocks.exe" if WINDOWS else "blocks")
        subprocess.run(["odin","build",".","-o:speed","-out:"+str(exe)],cwd=root,check=True)
        if memory()[1]<2048*MIB:
            raise RuntimeError("Insufficient headroom")
        stats = measure([exe],root,60,512*MIB,1400*MIB)
        log = (root/"output.log").read_text()
        if stats["status"]!="ok":
            raise RuntimeError((stats,log[-400:]))
        samples = {}
        for line in log.splitlines():
            dirty,rep,mode,ns,total = line.split()
            col = samples.setdefault(dirty,{}).setdefault(mode,[])
            if int(rep)!=len(col):
                raise RuntimeError(line)
            col.append(int(ns))
        if sum(len(x) for d in samples.values() for x in d.values())!=112:
            raise RuntimeError("Incomplete block experiment")
        with args.output.open("x") as f:
            json.dump(dict(hardware=hardware(),source=hashlib.sha256(code).hexdigest(),
                           samples_ns=samples,stats=stats),f,indent=2)


if __name__=="__main__":
    main()
