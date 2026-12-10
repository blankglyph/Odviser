"""Run the repeated lifetime probe against private generated projects."""
import argparse
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path

from run import BUILD, FLAGS, ROOT, binary, fingerprint, generate, hardware, lock_file
from monitor import MIB, measure, memory


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    BUILD.mkdir(parents=True, exist_ok=True)
    exe = binary("lifetime")
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        subprocess.run(["odin", "build", "tools/memory_lifetime", *FLAGS, "-out:"+str(exe)],
                       cwd=ROOT, check=True)
        folder = Path(tmp)
        cmd = [exe]
        datasets = {}
        for shape in ("stores", "receivers"):
            src, work = folder/shape, folder/(shape+"-cache")
            src.mkdir()
            work.mkdir()
            generate(src, shape, 10000)
            datasets[shape] = fingerprint(src)
            cmd.extend([src, work])
        cap = min(3000*MIB, memory()[1]//2)
        result = measure(cmd, folder, 180, cap, 1800*MIB)
        log = (folder/"output.log").read_text(errors="replace")
        if result["status"] != "ok":
            raise SystemExit(str(result)+"\n"+log[-1200:])
        samples = []
        for line in log.splitlines():
            cycle, phase, start, ready, arena, retired = line.split()
            samples.append(dict(cycle=int(cycle), phase=phase, start=int(start), ready=int(ready),
                                arena=int(arena), retired=int(retired)))
        if [(x["cycle"], x["phase"]) for x in samples] != [
                (i, p) for i in range(4) for p in ("fresh","refresh","cancel","cancel_search","cancel_hazards","cache","retired")]:
            raise SystemExit("Incomplete lifecycle")
        result.update(samples=samples, datasets=datasets, hardware=hardware(), flags=FLAGS,
                      sha256=hashlib.sha256(exe.read_bytes()).hexdigest())
        with args.output.open("x") as f:
            json.dump(result, f, indent=2)
            f.write("\n")
        print(result["status"], result["peak_bytes"], len(samples))


if __name__ == "__main__":
    main()
