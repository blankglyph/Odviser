"""Paired opt-in resident builds. Each child performs cold publication and one semantic edit."""
import argparse
import json
from pathlib import Path
import tempfile

import rows

SIZES = (10000, 100000, 250000, 500000, 1000000)
COUNTS = """
graph_producers graph_skipped graph_emitted graph_compared graph_synthetic graph_values
graph_forward_written graph_reverse_written graph_arcs_packed graph_temp_allocations graph_temp_bytes
graph_link_inputs external_shared partition_headers partition_hits partition_edges partition_values
partition_rows partition_created partition_bytes rows_forward_shared rows_backward_shared
row_bytes row_obsolete_bytes body_walks body_replays body_replay_links body_record_bytes
""".split()
TIMES = """
catalog declarations procedures linking row_freeze index points_to field_versions overview
partition_attach partition_capture memory_save verification
""".split()


def sample(result):
    out = dict(peak=result["peak_bytes"],cache=result["cache_bytes"])
    for i,phase in enumerate(("initial","edited")):
        r = result[phase]
        c = r["counts"]
        if c["graph_emitted"]+c["partition_edges"]+c["external_shared"] != r["edges"]:
            raise ValueError("incomplete producer accounting")
        out[phase] = dict(publish_ns=result["published_ns"][i],ready_ns=r["complete_ns"],
                          retained=r["retained_rss_bytes"],scan_us=result["scans"][i][0]/1000,
                          digest=str(result["scans"][i][1]),builder=r["storage"]["builder"],
                          values=r["values"],edges=r["edges"],limits=r["limits"],
                          counts={k:c[k] for k in COUNTS},
                          ns={k:r["times_ns"][k] for k in TIMES})
    return out


EXTERNAL = {
    "codec": (rows.ROOT/"../../Argenty/cache_codec","blocks.odin",
              b"encoded,e:=make([]u8,capacity)",b"encoded,e:=make([]u8,capacity+1)"),
    "optics": (rows.ROOT/"../../OdinOptics/optics","aberrations.odin",
               b"make([dynamic]Aberration_Ray,0,len(traced))",b"make([dynamic]Aberration_Ray,0,len(traced)+1)"),
}


def populate(folder,shape):
    if shape not in EXTERNAL:
        return rows.populate(folder,shape)
    root, name, old, new = EXTERNAL[shape]
    rows.snapshot(root,folder/"source")
    target = folder/"source"/name
    original = target.read_bytes()
    if old not in original:
        raise ValueError(f"review the edit anchor for {shape}")
    (folder/"replacement").write_bytes(original.replace(old,new,1))
    return target,original


def trials(root, binaries, out, args):
    for case in args.cases:
        lines = int(case) if case.isdecimal() else 0
        shape = "early" if lines else case
        if lines:
            rows.CASES["early"] = lines
        expected = None
        for i in range(args.repeat):
            pair = dict(case=case,repeat=i)
            previous = None
            for mode in (("control","attach") if i%2==0 else ("attach","control")):
                with tempfile.TemporaryDirectory(dir=root) as tmp:
                    d = Path(tmp)
                    target, original = populate(d,shape)
                    before = rows.fingerprint(d/"source")
                    free = rows.memory()[1]
                    try:
                        result = rows.run(binaries[mode],d,target,original,graph_only=args.graph_only)
                    except RuntimeError as exc:
                        if not any(x in str(exc) for x in ("memory_guard","insufficient headroom","timeout")):
                            raise
                        pair.update(guard=mode,free=free,reason=str(exc)[:180])
                        break
                    after = rows.fingerprint(d/"source")
                    if previous:
                        if before!=pair["before"] or after!=pair["after"]:
                            raise ValueError("input drift")
                        for j,phase in enumerate(("initial","edited")):
                            if (rows.compare_cache(previous[phase],result[phase]) or
                                previous["scans"][j][1]!=result["scans"][j][1]):
                                raise ValueError((case,i,phase,"graph or overview drift"))
                    current = (before,after,tuple(scan[1] for scan in result["scans"]))
                    if expected is not None and current!=expected:
                        raise ValueError((case,i,mode,"input or ordered graph drift across repeats"))
                    expected = current
                    previous=result
                    pair.update(before=before,after=after)
                    pair[mode]=sample(result)
            print(json.dumps(pair,separators=(",",":")),file=out,flush=True)
            if "guard" in pair:
                print(case,i,pair["reason"],flush=True)
                break
            a,b = (pair[m]["edited"] for m in ("control","attach"))
            print(case,i,a["counts"]["graph_emitted"],b["counts"]["graph_emitted"],
                  round(a["publish_ns"]/1e6),round(b["publish_ns"]/1e6),flush=True)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    cases = ["aliases","connected","recursive","ui",*map(str,SIZES)]
    p.add_argument("--cases",nargs="+",choices=cases+["engine",*EXTERNAL],default=cases)
    p.add_argument("--repeat",type=int,default=3)
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--graph-only",action="store_true",
                   help="Stop after index and freshness verification, no overview or disk Memory cache in either mode")
    args = p.parse_args()
    if args.repeat<1:
        p.error("positive repeat required")
    rows.BUILD.mkdir(exist_ok=True,parents=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        rows.lock_file(lock)
        root = Path(tmp)
        binaries = {}
        for mode in ("control","attach"):
            folder = root/mode
            folder.mkdir()
            binaries[mode]=rows.build(folder,None,identity=True,contributions=mode=="attach",graph_only=args.graph_only)
        with args.output.open("x") as out:
            print(json.dumps(dict(hardware=rows.hardware(),flags=rows.FLAGS,graph_only=args.graph_only,
                                  source=rows.fingerprint(root/"attach/src"))),file=out,flush=True)
            trials(root,binaries,out,args)


if __name__=="__main__":
    main()
