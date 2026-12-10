"""Resident images before/after rebinding. Run sequentially, using a fresh output path."""
import argparse
import json
from pathlib import Path
import tempfile
import rows
import contributions


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--reference",help="Resident reference revision, omitted for the working tree")
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--repeat",type=int,default=3)
    p.add_argument("--cases",nargs="+",choices=[*rows.CASES,*contributions.EXTERNAL],default=["early","scale","aliases","connected","recursive","ui"])
    p.add_argument("--verify",action="store_true",help="Rebuild and compare both graph directions after each scan. Discard timings.")
    args = p.parse_args()
    if args.verify and args.reference:
        p.error("graph verification requires the current row view API")
    if args.repeat<1:
        p.error("positive repeat required")
    rows.BUILD.mkdir(exist_ok=True,parents=True)
    revision = None
    if args.reference:
        revision = rows.output("git","rev-parse","--verify","--end-of-options",args.reference+"^{commit}")
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        rows.lock_file(lock)
        root=Path(tmp)
        exe=rows.build(root,revision,identity=True,verify_graph=args.verify)
        with args.output.open("x") as out:
            print(json.dumps(dict(reference=revision,verify_graph=args.verify,flags=rows.FLAGS,hardware=rows.hardware(),
                                  source=rows.fingerprint(root/"src"))),file=out,flush=True)
            for case in args.cases:
                for i in range(args.repeat):
                    with tempfile.TemporaryDirectory(dir=root) as workspace:
                        folder=Path(workspace)
                        target,original=contributions.populate(folder,case)
                        before=rows.fingerprint(folder/"source")
                        r=rows.run(exe,folder,target,original)
                        assert len(r["scans"])==2
                        r.update(case=case,repeat=i,before=before,after=rows.fingerprint(folder/"source"))
                        print(json.dumps(r,separators=(",",":")),file=out,flush=True)
                        c=r["edited"]["counts"]
                        print(case,i,c["rows_forward_shared"],c["rows_backward_shared"],round(r["published_ns"][1]/1e6),flush=True)


if __name__=="__main__":
    main()
